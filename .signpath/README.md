# Windows signing for release maintainers

## One-time setup

1. In SignPath, link the GitHub.com trusted build system to the organization and the `xcross` project. Set the repository to `https://github.com/arxdeus/xcross`. Keep origin verification enabled. Use [artifact-configuration.xml](artifact-configuration.xml) as the default configuration, including the required `version` parameter.
2. Use a dedicated CI user as Submitter for `test-signing` (test certificate, protected `main`) and `release-signing` (Foundation certificate, release tags). The CI user must be able to read its own requests and download the result. Assign a human Approver for releases, enable notifications and MFA. Do not put an approver token in Actions.
3. In the SignPath project, add a webhook notification:
   - URL: `https://api.github.com/repos/arxdeus/xcross/pages/builds`
   - Authentication: `Bearer <token>`, where the token is a fine-grained GitHub token for `arxdeus/xcross` only, with the single repository permission **Pages: write**. Renew it before it expires.
4. Under Settings > Secrets and variables > Actions, set repository secret `SIGNPATH_API_TOKEN` to the CI token. Set repository variable `SIGNPATH_ORGANIZATION_ID` to the SignPath organization UUID **last**. An unset ID disables signing. Don't change the settings during a run. Keep release assets mutable.
5. Run `gh workflow run release.yml --ref main` after merging. This submits both Windows archives using `test-signing` and publishes nothing. After the request completes, **Collect signed Windows archives** must start by itself and produce the `signed-xcross-windows` artifact. If it does not start, the webhook is not arriving: check the token first. GitHub also answers 403 to requests without a `User-Agent` header, and SignPath does not document whether it sends one. Check this before tagging a release.

## Release

Push the usual `vX.Y.Z` tag. After CI passes, GitHub publishes the release with unsigned Windows executables. Package publication and the website do not wait for SignPath either. In parallel, review the SignPath request linked in the run summary or notification. Check the source, commit, version, policy and both architectures. One approval covers both archives. No manual upload, download or signing command is needed.

There is no polling and no server. SignPath posts a webhook when the request completes. GitHub's dispatch endpoints reject the fixed SignPath payload, but the Pages build endpoint accepts it. It rebuilds the unchanged xcross.sh, and the end of that build starts [`signpath-complete.yml`](../.github/workflows/signpath-complete.yml). That workflow asks SignPath once about each release still missing its signatures and re-runs **Check signing status** in the original tag run. An approval given while the release is still running is picked up when that run ends.

The re-run verifies both signed archives against the originals, attests them for the same tag and commit, then checks the live tag, release ID and asset hashes. It stages the two ZIPs, both `.sha256` files and `SHA256SUMS.txt` under temporary names, verifies them, swaps names and removes the backups. It never rebuilds or republishes packages. Linux files are unchanged.

If signing fails or is denied, the release stays available with unsigned Windows executables. If the webhook was lost, run `gh workflow run signpath-complete.yml`. Approve within 30 days: GitHub cannot re-run older runs. If replacement is interrupted, re-run the failed job. It recognizes its staged files and backups by name and digest. GitHub cannot switch all five files atomically, so downloads during the switch may need a retry.

References: [Foundation terms](https://signpath.org/terms), [SignPath GitHub integration](https://docs.signpath.io/trusted-build-systems/github), [request status API](https://docs.signpath.io/build-system-integration), [Pages build API](https://docs.github.com/en/rest/pages/pages#request-a-github-pages-build).
