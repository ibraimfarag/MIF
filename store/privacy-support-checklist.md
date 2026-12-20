# Privacy policy & support checklist

Store policy 10.5.1 requires a reachable privacy policy URL for an app that
accesses personal information; a security tool that reads processes, files and
installed software must have one regardless. Work through this list before
submission — every box is a submission blocker until checked.

## Privacy policy

- [x] **URL decided and reachable without sign-in.** (verified 2026-12-20: HTTP 200 unauthenticated) Current candidate:
  `https://github.com/ibraimfarag/MIF/blob/main/docs/PRIVACY.md`
  (already written for this route). Open it in a private/incognito window and
  confirm it renders — a URL that requires login or 404s fails certification.
- [x] **Name updated.** `docs/PRIVACY.md` says **MICS — Machine Intel Cyber
  Security** (© 2026 KullWorks), effective 2026-12-19, publisher named as a
  person, no registered company claimed.
- [x] **Outbound-traffic table still true for the submitted build.**
  Re-checked 2026-12-20 against `engine/src/sync/mod.rs`: four default feeds
  every 6 hours (StevenBlack hosts, CISA KEV, botvrij.eu hashes, ipdeny.com
  country zones — the last two were missing from §3 and are now in it), NVD
  only on a user-started scan, `dns.google`/`1.1.1.1` probe, update check
  only when configured, Report Bug mailto only on the user's press.
- [x] **Arabic privacy summary.** `docs/PRIVACY.ar.md` (2026-12-20) —
  `https://github.com/ibraimfarag/MIF/blob/main/docs/PRIVACY.ar.md`; use it
  for the Arabic listing's privacy field if Partner Center offers
  per-language URLs, otherwise the English URL.
- [ ] **Data-collection declarations match the policy.** In Partner Center's
  privacy / age-rating (IARC) questionnaire answer: no personal data
  collected, no account, no ads, no in-app purchases, no location, no
  user-generated content. The NVD lookup (installed-product identifiers sent
  only on a user-started scan) is disclosed in the policy — keep the
  questionnaire answer consistent with that disclosure.
- [x] **Same URL everywhere** in the repo (`docs/STORE.md`,
  `restricted-capabilities.md`, listings). Partner Center field itself is
  set at upload time — check it there.

## Support

- [x] **Support URL decided.** `https://github.com/ibraimfarag/MIF/issues`
  (HTTP 200 unauthenticated, 2026-12-20). Monitoring it is the account
  owner's habit, not a build step.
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
