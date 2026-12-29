# Windows signing for release maintainers

## One-time setup

1. In SignPath, link the GitHub.com trusted build system to the organization and the `xcross` project. Set the repository to `https://github.com/arxdeus/xcross`. Keep origin verification enabled. Use [artifact-configuration.xml](artifact-configuration.xml) as the default configuration, including the required `version` parameter.
2. Use a dedicated CI user as Submitter for `test-signing` (test certificate, protected `main`) and `release-signing` (Foundation certificate, release tags). The CI user must be able to read its own requests and download the result. Assign a human Approver for releases, enable notifications and MFA. Do not put an approver token in Actions.
3. Under GitHub Settings > Environments, verify that `signpath-5m`, `signpath-10m`, `signpath-30m`, `signpath-60m`, `signpath-360m` and `signpath-1440m` have wait timers matching the minutes in their names. They need no secrets or reviewers. GitHub creates missing environments **without** timers. Keep release assets mutable and retain Actions artifacts for longer than seven days.
4. Under Settings > Secrets and variables > Actions, set repository secret `SIGNPATH_API_TOKEN` to the CI token. Set repository variable `SIGNPATH_ORGANIZATION_ID` to the SignPath organization UUID **last**. An unset ID disables signing. Don't change the settings during a run.
5. Run `gh workflow run release.yml --ref main` after merging. This submits both Windows archives using `test-signing` and publishes nothing. Check `signed-xcross-windows` before tagging a release.

## Release

Push the usual `vX.Y.Z` tag. After CI passes, GitHub publishes the release with unsigned Windows executables. Package publication and the website do not wait for SignPath either. In parallel, review the SignPath request linked in the run summary or notification. Check the source, commit, version, policy and both architectures. One approval covers both archives. No manual upload, download or signing command is needed.

GitHub checks the same request after about 5, 10, 20, 30 and 60 minutes, hourly until hour 6, every six hours until day 1 and daily until day 7. No runner is allocated between checks. After `Completed`, the next check starts verification and skips later timers. The workflow verifies both signed archives against the originals, attests them for the same tag and commit, then checks the live tag, release ID and asset hashes. It stages the two ZIPs, both `.sha256` files and `SHA256SUMS.txt` under temporary names, verifies them, swaps names and removes the backups. It never rebuilds or republishes packages. Linux files are unchanged.

If signing fails, is denied or times out, the release stays available with unsigned Windows executables. After a timeout, wait for the existing request to complete and use **Re-run failed jobs** while the original artifacts are available. The final timer can add another day. Do not rerun submission unless you intend to create a new request. If replacement is interrupted, rerun the failed replacement job in the same run. It recognizes its staged files and backups by name and digest. GitHub cannot switch all five files atomically, so downloads during the switch may need a retry.

References: [Foundation terms](https://signpath.org/terms), [SignPath GitHub integration](https://docs.signpath.io/trusted-build-systems/github), [request status API](https://docs.signpath.io/build-system-integration), [GitHub wait timers](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments#wait-timer).
