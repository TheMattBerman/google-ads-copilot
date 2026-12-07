# Publish Checklist — Google Ads Copilot

Maintainer doc. Run this before every public release or share so no real client data, credentials, or internal-only artifacts leak. (`scripts/package/build-release.sh` leaves this file out of release bundles.)

---

## 1. Automated checks

```bash
export GADS_OFFLINE=1
./tests/run.sh                    # includes tests/test_privacy.sh and tests/test_docs.sh
python3 -B evals/run.py
./scripts/build-examples.sh && git diff --exit-code -- examples/
```

`tests/test_privacy.sh` fails on:
- any 10-digit number or `NNN-NNN-NNNN` pattern in tracked files outside `tests/fixtures/`, `evals/fixtures/` and `examples/`, except the sample IDs `1234567890`, `0000000000`, `1112223333`;
- `client_secret` / `refresh_token` values other than template placeholders (`YOUR_…`, `*-DO-NOT-LEAK`), and credential-shaped strings;
- any line of your **private denylist**, if it exists.

### Private client identifiers

Put real client business names, domains, account slugs and customer IDs — one per line — in:

```
~/.config/google-ads-copilot/publish-denylist.txt
```

That file is **never committed**. `tests/test_privacy.sh` and `scripts/package/build-release.sh` grep the tree / the staged bundle for every line in it. Owner spot check:

```bash
[ ! -f ~/.config/google-ads-copilot/publish-denylist.txt ] || ! grep -RInFf ~/.config/google-ads-copilot/publish-denylist.txt --exclude-dir=.git .
```

---

## 2. Credentials

- [ ] No credentials in the repo. The kit keeps them in `~/.config/google-ads-copilot/` (`gads-auth.sh --init`), outside any checkout.
- [ ] Legacy local files stay gitignored: `data/google-ads-adc-authorized-user.json`, `data/google-ads-mcp.test.env.sh`, `*.env`.
- [ ] `scripts/` contains no hardcoded customer IDs, tokens, or API keys.

---

## 3. Client data

Must not appear in public files: client business names, real customer IDs, real campaign names tied to identifiable businesses, client URLs, real dollar amounts, employee/contact names.

Fictional names safe for public use:
- **Acme Equipment Co.** (CID `1234567890`) — industrial equipment seller
- **Acme Plumbing** (slug `acme-plumbing`) — local service business used in draft-name examples
- **Metro Recycling LLC** (CID `1112223333`) — local recycling facility
- **Precision CRM** — SaaS CRM for law firms (original synthetic examples)
- Use `example.com` domains, never real URLs

`examples/internal/`, `workspace/` and `reports/` are gitignored and never shipped.

---

## 4. What ships

`scripts/package/build-release.sh` (version from `VERSION`) stages: top-level docs, `CLAUDE.md`, `AGENTS.md`, `VERSION`, `LICENSE`, `install.sh`, `uninstall.sh`, `google-ads/`, `skills/`, `agents/`, `scripts/`, `drafts/`, `data/`, `evals/`, `tests/`, `examples/` (minus `internal/`), `workspace-template/`.

It excludes: this checklist, `workspace/`, `examples/internal/`, `reports/`, `.github/`, `__pycache__/`, local credential files. It fails on credential-shaped strings and on any denylist hit.

---

## 5. Content pass

- [ ] README reads as a project introduction, not a dev log
- [ ] No "we tested on X's account" language — use "tested on real accounts"
- [ ] Examples are realistic but clearly fictional
- [ ] CHANGELOG is current and `VERSION` matches it

---

## 6. Functional checks

- [ ] `./install.sh --target "$(mktemp -d)" --dry-run` and a real install to a temp dir work
- [ ] `./uninstall.sh --target <that dir>` leaves it empty
- [ ] `./install.sh <dist/google-ads-copilot-$(cat VERSION).tar.gz> --target "$(mktemp -d)"` works
- [ ] CI is green on ubuntu-latest and macos-latest

---

Last updated: 2026-12-07
