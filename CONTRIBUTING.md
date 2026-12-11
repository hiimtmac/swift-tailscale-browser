# Contributing to swift-tailscale-browser

This package is part of the swift-tailscale family and follows the core [contributing guide](https://github.com/hiimtmac/swift-tailscale/blob/main/CONTRIBUTING.md): its scope rules, one concept per pull request, reference-behavior and difference rules, and the Swift language and safety rules. Read it before opening a pull request.

## Set up a checkout

The `Makefile` includes the shared targets from a `swift-tailscale` checkout beside this one (`../swift-tailscale`; override with `CORE=…`):

```sh
git clone https://github.com/hiimtmac/swift-tailscale.git ../swift-tailscale
make help
```

## Required checks

```sh
make build browsers test   # build, install the pinned Playwright browsers, run the browser suites
make lint
```

The browser suites compile the core sources from `CORE`. The package manifest requires `swift-tailscale` from GitHub `main`; `export TAILSCALE_LOCAL_DEPS=1` selects the checkout beside this one instead.

Say in the pull request what you ran. Changes that need a matching core change land together with it.

## Licensing and security

Contributions are accepted under the package's [BSD-3-Clause license](LICENSE). Report vulnerabilities privately through the repository's **Security** tab (**Report a vulnerability**), not in public issues.
