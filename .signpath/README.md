# Windows signing for release maintainers

## One-time setup

1. In SignPath, link the GitHub.com trusted build system to the organization and the `xcross` project. Set the repository to `https://github.com/arxdeus/xcross`. Keep origin verification enabled. Use [artifact-configuration.xml](artifact-configuration.xml) as the default configuration, including the required `version` parameter.
2. Use a dedicated CI user as Submitter for `test-signing` (test certificate, protected `main`) and `release-signing` (Foundation certificate, release tags). The CI user must be able to read its own requests and download the result. Assign a human Approver for releases, enable notifications and MFA. Do not put an approver token in Actions.
3. Under GitHub Settings > Environments, verify that `signpath-5m`, `signpath-10m`, `signpath-30m` and `signpath-60m` have wait timers of 5, 10, 30 and 60 minutes respectively. They need no secrets or reviewers. GitHub creates missing environments **without** timers, so configure them before enabling signing.
4. Under Settings > Secrets and variables > Actions, set repository secret `SIGNPATH_API_TOKEN` to the CI token. Set repository variable `SIGNPATH_ORGANIZATION_ID` to the SignPath organization UUID **last**. An unset ID keeps the original unsigned release path. Once configured, failed signing blocks publication. Don't change the settings during a run.
5. Run `gh workflow run release.yml --ref main` after merging. This submits both Windows archives using `test-signing` and publishes nothing. Check `signed-xcross-windows` before tagging a release.

## Release

Push the usual `vX.Y.Z` tag. After CI passes, review the SignPath request linked in the run summary or notification. Check the source, commit, version, policy and both architectures. One approval covers both archives. No manual upload, download or signing command is needed.

The submitter exits immediately after receiving a request ID. GitHub waits without a runner between short read-only status checks, roughly 5, 10, 20, 30, 60, 120, 180, 240 and 300 minutes after submission. On `Completed`, later checks are skipped. The workflow downloads and verifies both archives, attests them and checks the live tag again before publishing. The original tag run is preserved for pub.dev.

After a timeout, wait for the existing request to complete and use **Re-run failed jobs**. The last timer may add another hour. Do not re-run the submission job unless you intend to create a new request. Denied, canceled, unknown or failed requests never authorize publication.

References: [Foundation terms](https://signpath.org/terms), [SignPath GitHub integration](https://docs.signpath.io/trusted-build-systems/github), [request status API](https://docs.signpath.io/build-system-integration), [GitHub wait timers](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments#wait-timer).
