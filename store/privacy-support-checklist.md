# Privacy policy & support checklist

Store policy 10.5.1 requires a reachable privacy policy URL for an app that
accesses personal information; a security tool that reads processes, files and
installed software must have one regardless. Work through this list before
submission — every box is a submission blocker until checked.

## Privacy policy

- [ ] **URL decided and reachable without sign-in.** Current candidate:
  `https://github.com/ibraimfarag/MIF/blob/main/docs/PRIVACY.md`
  (already written for this route). Open it in a private/incognito window and
  confirm it renders — a URL that requires login or 404s fails certification.
- [ ] **Name updated.** `docs/PRIVACY.md` still says "MI CS"; the product is now
  **MICS — Machine Intel Cyber Security** (© 2026 KullWorks). Update the title,
  body references and the effective date/version in the same commit, and state
  who the publisher is exactly as Partner Center shows it
  (`publisherDisplayName`). Do not claim a registered company.
- [ ] **Outbound-traffic table still true for the submitted build.** Re-check
  `docs/PRIVACY.md` §3 against the engine: intel feeds (StevenBlack hosts,
  CISA KEV) on by default every 6 hours, NVD lookup only on a user-started
  scan, `dns.google`/`1.1.1.1` connectivity probe, update check only when
  configured/pressed. Any new destination means the policy changes in the same
  commit (AGENTS.md rule 8) — and the listing text in `listing.en.md` /
  `listing.ar.md` must stay consistent with it.
- [ ] **Arabic privacy summary.** The Arabic listing promises no telemetry; if
  an Arabic listing is submitted, provide at least an Arabic summary of the
  policy (or a full translation) at a stable URL and link it from the Arabic
  listing's privacy field if Partner Center offers per-language URLs.
- [ ] **Data-collection declarations match the policy.** In Partner Center's
  privacy / age-rating (IARC) questionnaire answer: no personal data
  collected, no account, no ads, no in-app purchases, no location, no
  user-generated content. The NVD lookup (installed-product identifiers sent
  only on a user-started scan) is disclosed in the policy — keep the
  questionnaire answer consistent with that disclosure.
- [ ] **Same URL everywhere.** Privacy URL in Partner Center, in
  `docs/STORE.md`, and in the notes for certification
  (`restricted-capabilities.md`) are identical.

## Support

- [ ] **Support URL decided and monitored.** Current candidate:
  `https://github.com/ibraimfarag/MIF/issues`. Confirm issues are enabled and
  that whoever owns the account actually reads them; an unmonitored support
  link is a certification and rating risk.
- [ ] **Support email (optional but recommended).** If a KullWorks mailbox is
  used, create/confirm it first and test it receives mail before entering it
  in Partner Center. Never enter an address that has not been test-mailed.
- [ ] **Website URL** (optional): repository URL above, or the KullWorks site
  only if it has a real MICS page — do not link a page that does not mention
  the product.
- [ ] **Security-report route stays private:** GitHub Security Advisories
  (`/security/advisories/new`), as the privacy policy already states. Do not
  ask users to post vulnerability details in public issues.
- [ ] **In-app pointers agree.** Settings/About links inside the app point at
  the same privacy and support URLs entered in Partner Center.

## Pre-submission sweep

- [ ] Package built with `-StoreConfig` (unsigned, `serviceMode: "None"` for
  the first submission), version fourth part `0`, higher than any previous
  submission.
- [ ] `scripts\verify-wack.ps1` run elevated against the exact `.msix` being
  uploaded; report `OVERALL_RESULT` recorded, failures fixed or explained.
- [ ] Restricted-capability justification pasted from
  `restricted-capabilities.md` (Submission options page).
- [ ] Notes for certification pasted, including how to install/remove the
  optional helper and that Defender is never disabled.
- [ ] Screenshots per `docs/STORE.md` §4, per language, no real user data.
- [ ] Age-rating questionnaire answered by the account holder.
- [ ] Pricing: Free. Markets: decide explicitly (Egypt + worldwide default is
  a choice, not an accident). Discoverability: public listing.
