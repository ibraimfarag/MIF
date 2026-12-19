//! Running an external tool with a deadline — the unix twin of the
//! Windows module, same contract: every command the engine spawns goes
//! through [`ToolCall`], the child is killed at the deadline, and both
//! pipes are drained while waiting so a chatty tool cannot deadlock
//! against a full pipe buffer.

use anyhow::{Context, Result};
use std::ffi::OsString;
use std::io::Read;
use std::process::Stdio;
use std::time::{Duration, Instant};

/// What a finished child produced.
#[derive(Debug, Clone)]
pub struct CommandOutput {
    /// `true` when the process exited with code 0.
    pub success: bool,
    /// stdout followed by stderr, lossily decoded.
    pub text: String,
}

/// One external tool the engine runs: what it is, how long it may take,
/// and the name of the operation it performs (what the timeout error
/// reports, so a stalled tool never times out anonymously).
#[derive(Debug, Clone)]
pub struct ToolCall {
    program: &'static str,
    args: Vec<OsString>,
    what: &'static str,
    timeout: Duration,
}

impl ToolCall {
    pub fn new(what: &'static str, program: &'static str, timeout: Duration) -> Self {
        Self {
            program,
            args: Vec::new(),
            what,
            timeout,
        }
    }

    /// Appends one argument.
    pub fn arg(mut self, arg: impl Into<OsString>) -> Self {
        self.args.push(arg.into());
        self
    }

    /// Appends a whole argument list.
    pub fn args<I, S>(mut self, args: I) -> Self
    where
        I: IntoIterator<Item = S>,
        S: Into<OsString>,
    {
        self.args.extend(args.into_iter().map(Into::into));
        self
    }

    /// Replaces the deadline (tests shrink it so a proven deadline
    /// costs 300 ms instead of the production budget).
    #[cfg(test)]
    pub fn with_timeout(mut self, timeout: Duration) -> Self {
        self.timeout = timeout;
        self
    }

    /// The operation's name, exactly as it appears in the timeout error.
    #[cfg(test)]
    pub fn what(&self) -> &'static str {
        self.what
    }

    pub fn run(&self) -> Result<CommandOutput> {
        spawn_with_deadline(self.program, &self.args, self.what, self.timeout)
    }

    /// Points the same call at another program, keeping name and
    /// deadline. Test-only, as on Windows.
    #[cfg(test)]
    pub fn retarget(mut self, program: &'static str, args: &[&str]) -> Self {
        self.program = program;
        self.args = args.iter().map(OsString::from).collect();
        self
    }
}

fn spawn_with_deadline(
    program: &str,
    args: &[OsString],
    what: &str,
    timeout: Duration,
) -> Result<CommandOutput> {
    let mut command = std::process::Command::new(program);
    command
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    super::elevation::hide_console(&mut command);

    let mut child = command
        .spawn()
        .with_context(|| format!("failed to launch {program} ({what})"))?;

    let stdout = child.stdout.take().map(read_in_background);
    let stderr = child.stderr.take().map(read_in_background);

    let deadline = Instant::now() + timeout;
    let status = loop {
        match child.try_wait().with_context(|| format!("waiting for {program}"))? {
            Some(status) => break status,
            None => {
                if Instant::now() >= deadline {
                    let _ = child.kill();
                    let _ = child.wait();
                    anyhow::bail!(
                        "{what} did not finish within {}s — the tool was stopped so it could \
                         not block the engine",
                        timeout.as_secs()
                    );
                }
                std::thread::sleep(Duration::from_millis(50));
            }
        }
    };

    let text = format!(
        "{}{}",
        stdout.map(join_reader).unwrap_or_default(),
        stderr.map(join_reader).unwrap_or_default()
    );
    Ok(CommandOutput {
        success: status.success(),
        text,
    })
}

type Reader = std::thread::JoinHandle<String>;

fn read_in_background<R: Read + Send + 'static>(mut stream: R) -> Reader {
    std::thread::spawn(move || {
        let mut buffer = Vec::new();
        let _ = stream.read_to_end(&mut buffer);
        String::from_utf8_lossy(&buffer).into_owned()
    })
}

fn join_reader(reader: Reader) -> String {
    reader.join().unwrap_or_default()
}

/// Proves one call site's deadline, as on Windows: runs *its* call
/// against a program that never returns and asserts the deadline fires
/// and names the call.
#[cfg(test)]
pub(crate) fn assert_deadline_is_enforced(call: ToolCall) {
    let what = call.what().to_string();
    let started = Instant::now();
    let err = call
        .retarget("sleep", &["10"])
        .with_timeout(Duration::from_millis(300))
        .run()
        .expect_err("a call whose program outlives the deadline must fail");
    let message = format!("{err:#}");
    assert!(message.contains(&what), "the timeout error must name the call site ({what}): {message}");
    assert!(message.contains("did not finish within"), "{message}");
    assert!(started.elapsed() < Duration::from_secs(5), "{what}: deadline not enforced");
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn captures_output_from_a_command_that_finishes() {
        let out = ToolCall::new("the test command", "echo", Duration::from_secs(10))
            .arg("hello-deadline")
            .run()
            .expect("a short command finishes");
        assert!(out.success, "{out:?}");
        assert!(out.text.contains("hello-deadline"), "{out:?}");
    }

    #[test]
    fn a_hung_command_is_killed_at_the_deadline() {
        assert_deadline_is_enforced(ToolCall::new("the hung step", "sleep", Duration::from_secs(10)));
    }
}
