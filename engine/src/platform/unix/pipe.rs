//! Unix domain socket JSON-RPC server — the transport the named pipe
//! is on Windows (`docs/PLATFORM-PARITY.md` §3 blocker 2).
//!
//! Same contract as the pipe: one connection per client, newline JSON,
//! every connected client also receives the engine's push traffic
//! (`event`, `progress`) through the shared broadcast channel in
//! [`crate::jobs`], one request line capped at 1 MB, at most 32
//! requests in flight per connection, and the accept loop never exits
//! on a transient error.
//!
//! Who may connect is decided the unix way, in two layers that mirror
//! the pipe ACL:
//! 1. the socket file is `0600` inside a per-user runtime directory
//!    (`$XDG_RUNTIME_DIR` on Linux, the per-user `$TMPDIR` on macOS),
//!    so another local user cannot even open it;
//! 2. the peer credentials the kernel reports (`SO_PEERCRED` /
//!    `getpeereid`, see `super::caller`) name the client's uid and
//!    pid, and the dispatcher's caller gate treats a foreign uid as
//!    below Medium — reads only, unless the image is this product.

use anyhow::{Context, Result};
use serde_json::json;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::io::AsRawFd;
use std::path::PathBuf;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::{UnixListener, UnixStream};
use tokio::sync::{broadcast, mpsc};
use tracing::{info, warn};

use crate::rpc::JsonRpcRequest;

/// The socket file name inside the runtime directory.
pub const SOCKET_NAME: &str = "mics_engine.sock";

/// Kept for call-site parity with Windows.
pub const PIPE_NAME: &str = SOCKET_NAME;

/// The directory the socket lives in when `MICS_PIPE_NAME` does not
/// name a path: `$XDG_RUNTIME_DIR` (per-user, `0700`, tmpfs — the
/// documented place for exactly this), else `$TMPDIR` (per-user on
/// macOS), else `/tmp`.
fn runtime_dir() -> PathBuf {
    for var in ["XDG_RUNTIME_DIR", "TMPDIR"] {
        if let Some(dir) = std::env::var_os(var).filter(|v| !v.is_empty()) {
            // Our own subdirectory: the packaged user unit creates it
            // via RuntimeDirectory=mics, and a 0700 directory of ours
            // is what makes the socket's 0600 meaningful even when
            // the parent is a shared /tmp.
            return PathBuf::from(dir).join("mics");
        }
    }
    PathBuf::from("/tmp/mics")
}

/// The socket path for a configured name. A value containing `/` is a
/// path and is used as-is (the test hook); a bare name is a socket
/// file of that name in the runtime directory, mirroring how a bare
/// pipe name and `\\.\pipe\<name>` name the same pipe on Windows.
pub fn pipe_path(name: &str) -> String {
    socket_path_for(name).to_string_lossy().into_owned()
}

fn socket_path_for(name: &str) -> PathBuf {
    let name = name.trim();
    if name.contains('/') {
        PathBuf::from(name)
    } else if name.is_empty() {
        runtime_dir().join(SOCKET_NAME)
    } else {
        runtime_dir().join(format!("{name}.sock"))
    }
}

/// The same name without directory or `.sock`, for callers that add
/// them back.
pub fn bare_pipe_name(value: &str) -> String {
    let value = value.trim();
    let base = value.rsplit('/').next().unwrap_or(value);
    base.strip_suffix(".sock").unwrap_or(base).to_string()
}

/// Socket path actually served. `MICS_PIPE_NAME` isolates a test/dev
/// engine from the real one (same code path, different socket).
pub fn resolved_socket_path() -> PathBuf {
    match std::env::var("MICS_PIPE_NAME") {
        Ok(name) if !name.trim().is_empty() => socket_path_for(&name),
        _ => runtime_dir().join(SOCKET_NAME),
    }
}

/// Pipe name actually served, as text (status/log call sites).
pub fn resolved_pipe_name() -> String {
    resolved_socket_path().to_string_lossy().into_owned()
}

const BACKOFF: std::time::Duration = std::time::Duration::from_millis(300);

/// Binds the socket, clearing a stale file left by a crashed engine.
/// A socket another live engine answers on is never unlinked: that
/// would orphan the running engine and start a rival, which the
/// single-instance lock already refused — reaching here with a live
/// socket means the lock and the socket disagree, and stopping is the
/// honest answer.
fn bind(path: &std::path::Path) -> Result<UnixListener> {
    if let Some(parent) = path.parent().filter(|p| !p.as_os_str().is_empty()) {
        let created = !parent.exists();
        std::fs::create_dir_all(parent)
            .with_context(|| format!("create {}", parent.display()))?;
        if std::fs::symlink_metadata(parent)
            .map(|m| m.file_type().is_symlink())
            .unwrap_or(false)
        {
            anyhow::bail!(
                "engine socket directory {} is a symlink; refusing",
                parent.display()
            );
        }
        if created {
            let _ = std::fs::set_permissions(parent, std::fs::Permissions::from_mode(0o700));
        }
    }
    match UnixListener::bind(path) {
        Ok(listener) => Ok(listener),
        Err(e) if e.kind() == std::io::ErrorKind::AddrInUse => {
            // Someone may be serving, or a crash left the file. Ask.
            use std::os::unix::fs::FileTypeExt;
            let is_socket = std::fs::symlink_metadata(path)
                .map(|m| m.file_type().is_socket())
                .unwrap_or(false);
            if !is_socket {
                anyhow::bail!(
                    "{} exists and is not a socket; refusing to remove it",
                    path.display()
                );
            }
            match std::os::unix::net::UnixStream::connect(path) {
                Ok(_) => anyhow::bail!(
                    "another engine is already serving {} — refusing to take its socket",
                    path.display()
                ),
                // Permission denied means a live socket owned by
                // somebody else; unlinking it would steal their
                // endpoint. Only a refused connection is stale.
                Err(e) if e.kind() == std::io::ErrorKind::PermissionDenied => {
                    anyhow::bail!(
                        "engine socket {} belongs to another user; refusing to take it",
                        path.display()
                    )
                }
                Err(_) => {
                    std::fs::remove_file(path)
                        .with_context(|| format!("remove stale socket {}", path.display()))?;
                    UnixListener::bind(path)
                        .with_context(|| format!("bind {}", path.display()))
                }
            }
        }
        Err(e) => Err(e).with_context(|| format!("bind {}", path.display())),
    }
}

pub async fn run_pipe_server() -> Result<()> {
    let path = resolved_socket_path();
    let listener = bind(&path)?;
    // 0600 before the first accept: the file's mode is the first half
    // of the ACL (the peer-credential check is the second).
    if let Err(e) = std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600)) {
        warn!("engine socket permissions not tightened ({e}) — relying on the runtime directory");
    }
    info!("Starting unix socket server on {}", path.display());
    // Bounded clients: each connection spawns tasks and a writer
    // queue, so an unbounded accept loop is a local memory DoS.
    let clients = std::sync::Arc::new(tokio::sync::Semaphore::new(64));
    loop {
        if crate::lifecycle::requested() {
            break;
        }
        tokio::select! {
            accepted = listener.accept() => {
                match accepted {
                    Ok((stream, _addr)) => {
                        let Ok(permit) = clients.clone().try_acquire_owned() else {
                            warn!("socket client refused: too many connections");
                            drop(stream);
                            continue;
                        };
                        info!("client connected to socket");
                        tokio::spawn(async move {
                            let _permit = permit;
                            if let Err(e) = handle_client(stream).await {
                                warn!("socket client ended: {e:#}");
                            }
                        });
                    }
                    Err(e) => {
                        warn!("socket accept failed ({e}) — retrying");
                        tokio::time::sleep(BACKOFF).await;
                    }
                }
            }
            _ = crate::lifecycle::wait() => {
                info!("stop requested while waiting for a client — closing the socket");
                break;
            }
        }
    }
    // The `shutdown` answer is written by a task of its own; give it
    // the same bounded pause the pipe server gives it.
    tokio::time::sleep(std::time::Duration::from_millis(250)).await;
    let _ = std::fs::remove_file(&path);
    info!("socket server stopped");
    Ok(())
}

async fn handle_client(stream: UnixStream) -> Result<()> {
    // Who is on the other end, asked once and before the split: the
    // dispatcher's caller gate needs the client's uid and image, and
    // an unidentifiable peer is below Medium, never a permission.
    let peer = super::caller::identify_socket(stream.as_raw_fd());
    // Push traffic (alert cards, guard events) is the user's private
    // state: only a same-uid or root peer receives it. A foreign uid
    // that somehow reached the socket gets request/response reads
    // the dispatcher allows, never the notification stream.
    let may_receive_push = peer.is_administrator
        || peer
            .integrity
            .is_some_and(|level| level >= super::integrity::MEDIUM);
    let (rd, wr) = tokio::io::split(stream);
    let (out_tx, mut out_rx) = mpsc::channel::<String>(256);

    // One writer owns the write half: responses and pushed
    // notifications are serialized here so two tasks can never
    // interleave half a line.
    let mut writer = wr;
    let writer_task = tokio::spawn(async move {
        while let Some(line) = out_rx.recv().await {
            if writer.write_all(line.as_bytes()).await.is_err() {
                break;
            }
            if writer.write_all(b"\n").await.is_err() {
                break;
            }
            if writer.flush().await.is_err() {
                break;
            }
        }
    });

    // Forward engine push traffic (guard events, job progress) to
    // this client. Cards raised before this client existed are
    // replayed first; subscribing first keeps a later card from
    // being both live and replayed.
    let mut events = crate::jobs::subscribe();
    if may_receive_push {
        for card in crate::notify::alert::take_pending() {
            let _ = out_tx.try_send(crate::jobs::envelope(
                crate::notify::alert::CARD_METHOD,
                card,
            ));
        }
    }
    let notify_tx = out_tx.clone();
    let notify_task = tokio::spawn(async move {
        loop {
            match events.recv().await {
                Ok(msg) => {
                    if !may_receive_push {
                        continue;
                    }
                    // A slow client drops notifications rather than
                    // growing an unbounded queue in the engine.
                    match notify_tx.try_send(msg) {
                        Ok(()) => {}
                        Err(mpsc::error::TrySendError::Full(_)) => {
                            warn!("socket client too slow; dropping a notification");
                        }
                        Err(mpsc::error::TrySendError::Closed(_)) => break,
                    }
                }
                Err(broadcast::error::RecvError::Lagged(n)) => {
                    warn!("socket client lagged, dropped {n} notifications");
                }
                Err(broadcast::error::RecvError::Closed) => break,
            }
        }
    });

    let mut reader = BufReader::new(rd);
    let mut line = String::new();
    // Bounded work per connection, as on the pipe: 1 MB a line, 32
    // requests in flight.
    let permits = std::sync::Arc::new(tokio::sync::Semaphore::new(32));
    loop {
        line.clear();
        let n = tokio::io::AsyncReadExt::take(&mut reader, 1024 * 1024)
            .read_line(&mut line)
            .await
            .context("read socket")?;
        if n == 0 {
            break;
        }
        if line.len() >= 1024 * 1024 && !line.ends_with('\n') {
            warn!("socket client sent a line over the 1 MB limit - closing");
            break;
        }
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        match serde_json::from_str::<JsonRpcRequest>(trimmed) {
            Ok(req) => {
                let Ok(permit) = permits.clone().try_acquire_owned() else {
                    let err = json!({
                        "jsonrpc": "2.0",
                        "id": req.id,
                        "error": { "code": -32000, "message": "engine busy: too many requests in flight" },
                    });
                    let _ = out_tx.try_send(err.to_string());
                    continue;
                };
                let tx = out_tx.clone();
                let peer = peer.clone();
                tokio::spawn(async move {
                    let _permit = permit;
                    let resp =
                        crate::dispatcher::Dispatcher::handle_request(req, Some(&peer)).await;
                    if let Ok(text) = serde_json::to_string(&resp) {
                        let _ = tx.send(text).await;
                    }
                });
            }
            Err(e) => {
                let err = json!({
                    "jsonrpc": "2.0",
                    "id": null,
                    "error": { "code": -32700, "message": format!("parse error: {e}") },
                });
                let _ = out_tx.try_send(err.to_string());
            }
        }
    }

    drop(out_tx);
    notify_task.abort();
    let _ = writer_task.await;
    info!("client disconnected from socket");
    Ok(())
}

/// Pushes a JSON-RPC notification to every connected client.
pub fn notify(method: &str, params: serde_json::Value) {
    crate::jobs::notify(method, params);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_bare_name_and_a_path_name_the_same_socket_shape() {
        assert_eq!(bare_pipe_name("/run/user/1000/mics_engine.sock"), "mics_engine");
        assert_eq!(bare_pipe_name("mics_engine"), "mics_engine");
        assert!(pipe_path("mics_engine").ends_with("mics_engine.sock"));
        assert_eq!(pipe_path("/tmp/x/engine.sock"), "/tmp/x/engine.sock");
    }

    #[tokio::test]
    async fn a_client_is_answered_and_identified() {
        let dir = std::env::temp_dir().join(format!("mics-sock-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("engine.sock");
        let listener = bind(&path).expect("bind");
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600)).unwrap();
        let mode = std::fs::metadata(&path).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode, 0o600, "the socket file is the first half of the ACL");

        let server = tokio::spawn(async move {
            let (stream, _) = listener.accept().await.unwrap();
            handle_client(stream).await
        });
        let mut client = UnixStream::connect(&path).await.expect("connect");
        client
            .write_all(b"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\n")
            .await
            .unwrap();
        let mut reader = BufReader::new(client);
        let mut line = String::new();
        // Push traffic (parked cards) may precede the answer; read
        // until the pong arrives, bounded.
        let mut pong = false;
        for _ in 0..20 {
            line.clear();
            let n = tokio::time::timeout(
                std::time::Duration::from_secs(5),
                reader.read_line(&mut line),
            )
            .await
            .expect("answer in time")
            .expect("read");
            assert!(n > 0, "connection closed before the answer");
            if line.contains("pong") {
                pong = true;
                break;
            }
        }
        assert!(pong, "ping must be answered over the socket");
        drop(reader);
        let _ = tokio::time::timeout(std::time::Duration::from_secs(5), server).await;
        let _ = std::fs::remove_dir_all(&dir);
    }
}
