# Releasing v2.0

Steps 1 to 6 were done on 11 and 12 December 2026; step 7 is still ahead. The notes on what went wrong that day are in the steps, for the next release that works like this one.

The checklist for Phase 6 of the [v2.0 plan](v2-plan.md) on release day. The Pi runs v2 since 8 December 2026, but Argo CD on it still follows the branch `v2`. Releasing means: `v2` becomes `main`, the Pi follows `main` again, and the old credentials go.

Plan about an hour on a day when the Pi has run quietly. Every step touches the YubiKey (daily key) several times. Work through the steps in this order; each one says what it changes.

## Before the day

- The fix pull requests are merged into `v2`.
- On the Pi as root, `/home/aaron/luna-sovereign-mesh/host/scripts/switch-to-main.sh --check` reports only the two obstacles that the release removes: `main` does not contain the clone's state yet, and `origin/v2` has commits that are not in `main`. Anything else it reports, fix first.
- The way back to v1 ([migration-v1-to-v2.md, If it fails](migration-v1-to-v2.md#if-it-fails)) works until step 6. After that it is gone.

## 1. Sign commits with the YubiKey (6.2)

`main` will accept only signed commits (step 5). Until now, the commits on the laptop are not signed; only the merge commits GitHub creates are. Set up signing first, so that everything from step 2 on is signed.

Git signs with `ssh-keygen`. The one macOS ships cannot use a security key, so Git has to call the one from Homebrew. It goes through the wrapper `~/.local/bin/ssh-keygen-sign`, which shows "YubiKey berühren" first, like the wrappers for `ssh` and `gh`; without it the key blinks with no notice and the signature fails if nobody touches it in time. Without the wrapper, set `gpg.ssh.program` to `/opt/homebrew/bin/ssh-keygen`.

On the laptop:

```bash
git config --global gpg.format ssh
git config --global gpg.ssh.program ~/.local/bin/ssh-keygen-sign
git config --global user.signingkey ~/.ssh/id_ed25519_sk_alltag
git config --global commit.gpgsign true
git config --global tag.gpgsign true
```

On GitHub: Settings → SSH and GPG keys → New SSH key, key type **Signing Key**, once for each of the three public keys in `~/.ssh/` (`id_ed25519_sk_alltag.pub`, `id_ed25519_sk_yubikey1.pub`, `id_ed25519_sk_yubikey2.pub`). Then a commit signed with any key on either YubiKey shows as verified, also when the daily key is lost and `user.signingkey` points at another one. The commit email (`git config user.email`) must be one of your verified addresses on GitHub, otherwise GitHub does not show the commits as verified.

From now on every commit and tag asks for a touch.

## 2. Bring `main` into `v2` (6.3, part 1)

`main` holds v1 plus three commits: #104, which merged the whole of `v2` by mistake on 6 December 2026, its revert, and the merge of #105. A plain merge of `v2` into `main` would apply that revert again and drop early v2 work; tried on 10 December 2026, it stopped with conflicts in 35 files.

So first `v2` takes in `main` without taking over anything from it (`git merge -s ours`): Git records `main` as merged, and the files stay exactly those of `v2`. In a branch from `v2`:

```bash
git fetch origin
git rev-list --oneline origin/v2..origin/main   # exactly the three commits above; anything else: stop and look
git switch -c v2-release origin/v2
git merge -s ours origin/main -m "Merge main into v2 for the v2.0 release (files stay as in v2)"
test "$(git rev-parse HEAD^{tree})" = "$(git rev-parse origin/v2^{tree})" && echo "files unchanged"
```

In the same branch, rename `## [Unreleased]` in `CHANGELOG.md` to `## [2.0.0] - <date>` and add a new empty `## [Unreleased]` above it. Open a pull request into `v2`, check that GitHub shows the commits as verified, wait for the checks, merge.

## 3. Merge `v2` into `main` and publish v2.0.0 (6.3, part 2)

1. Open a pull request from `v2` into `main` (`gh pr create --base main --head v2`). The old draft #56 is closed as merged since #104 and cannot be used.
2. After step 2 GitHub reports no conflicts, and the merge result is exactly the files of `v2`.
3. Merge it with **Create a merge commit**, not squash or rebase. `switch-to-main.sh` checks that `v2` is part of `main`'s history, and the history of the switch stays readable.
4. Check right away that the branch `v2` still exists. The repository deletes the head branch of a merged pull request, and `v2` is one: on 11 December 2026 it was gone a few minutes after the merge. Until step 4 the Pi follows `v2`, so Argo CD then shows every application as sync "Unknown" ("unable to resolve 'v2'"); the workloads keep running. Put it back at its last commit, the second parent of the merge commit:

   ```bash
   git fetch origin
   git push origin "$(git rev-parse origin/main^2):refs/heads/v2"
   ```

   The button "Restore branch" on the pull request does the same; on release day the click did not take.
5. Tag and publish, in your own terminal:

   ```bash
   git fetch origin
   git tag -s v2.0.0 origin/main -m "v2.0.0"
   git push origin v2.0.0
   gh release create v2.0.0 --verify-tag --title "v2.0.0" --notes-file <the 2.0.0 section of CHANGELOG.md>
   ```

From here on, commits and pull requests are written in English.

## 4. Switch the Pi to `main`

On the Pi as root (`ssh root@<pi>.<tailnet>.ts.net`, touch):

```bash
/home/aaron/luna-sovereign-mesh/host/scripts/switch-to-main.sh --check
/home/aaron/luna-sovereign-mesh/host/scripts/switch-to-main.sh
```

`--check` must now say "bereit für die Umstellung". The run then removes the branch setting `ARGO_REVISION=v2`, puts the clone on `main`, applies the OIDC secrets for Argo CD and Grafana, and runs `argo-upgrade.sh`, which asks once before kubara: answer `j`. It applies the apps from `clusters/dev/apps.enabled` again and ends with "Fertig" once every application is Synced/Healthy and nothing points at `v2` any more. If it stops, start it again; every step can run twice.

Then:

- Log in to Argo CD with "Pocket ID" ([security.md, Pocket ID](security.md#pocket-id), step 7). Keep the local admin password in the vault.
- repo-sync follows `main` again from the next night (04:15).

## 5. Require signed commits on `main` (6.2)

GitHub → Settings → Rules → Rulesets → "main schützen": switch on **Require signed commits** and save. The ruleset already requires a pull request with the three checks and forbids force pushes and deleting `main`; secret scanning with push protection is already on. Do not switch on "Require linear history": the release merge and later merges of branches are merge commits.

Switch it on only now: the pull request in step 3 brings the unsigned commits from before step 1, and the rule would have blocked it.

## 6. Revoke the old credentials (6.1)

Now the Pi runs on `main` with the new credentials, and the way back to v1 is no longer needed. Revoke what the v1 Pi used ([secrets.md, When the old ones go](secrets.md#when-the-old-ones-go)):

- the GitHub token with repository access (GitHub → Settings → Developer settings → Personal access tokens);
- the old registry token at Docker Hub;
- the old Tailscale OAuth client and auth keys (admin console, Settings: Keys and OAuth clients). Keep the two new OAuth clients: the Pi logs in with the one in `host/secrets/tailscale-oauth.yaml`, the app sidecars with `tailscale-pwa-oauth`;
- the v1 Pi and any other old machines in the tailnet (admin console → Machines).

Then tick 6.1, 6.2 and 6.3 in [v2-plan.md](v2-plan.md).

## 7. Two weeks later (6.4)

After two quiet weeks on `main`:

- delete `v2-migration` and its copy on the laptop;
- retire the old recovery key and the old age key;
- delete the branch `v2` on GitHub.

Not part of the release, still on the list: the Pi-hole password and its Homepage key, Beszel's login through Pocket ID and its Homepage user, Loki and Alloy (monitoring stage 2), and OpenClaw through its own app instead of Signal (5.6, done 18 December 2026).
