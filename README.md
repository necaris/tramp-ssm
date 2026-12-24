# tramp-ssm

[![CI](https://github.com/necaris/tramp-ssm/actions/workflows/ci.yml/badge.svg)](https://github.com/necaris/tramp-ssm/actions/workflows/ci.yml)

A [TRAMP](https://www.gnu.org/software/tramp/) method for [AWS Systems Manager Session Manager](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager.html).
Open files and shells on EC2 and SSM-managed instances without SSH keys,
bastions, or open inbound ports:

```
/ssm:i-0123456789abcdef0:/etc/hosts      instance ID, ambient AWS profile
/ssm:prod@web1:/var/log/                 short ComputerName, `prod' profile
/ssm:prod@web1.example.internal:~/       full ComputerName
```

Hostnames are resolved per AWS profile via `aws ssm describe-instance-information` (online Linux instances only)
and cached for the session. Ambiguous or unknown names are reported as TRAMP errors rather than connecting to the wrong machine.

Completion works for both parts: `/ssm:` completes AWS profiles from `~/.aws/config` (or `AWS_CONFIG_FILE`), and `/ssm:prod@` completes the
instances visible to that profile.

## Requirements

- Emacs 30.1 or later
- [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html) and the [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html)
- IAM permissions for `ssm:StartSession` and `ssm:DescribeInstanceInformation`

## Installation

With `use-package`'s `:vc` keyword:

```elisp
(use-package tramp-ssm
  :vc (:url "https://github.com/necaris/tramp-ssm")
  :after tramp
  :config (tramp-ssm-setup))
```

## Customization

| Variable                     | Default | Purpose                                         |
|------------------------------|---------|-------------------------------------------------|
| `tramp-ssm-aws-program`      | `"aws"` | AWS CLI executable                              |
| `tramp-ssm-method`           | `"ssm"` | TRAMP method name (re-run `tramp-ssm-setup`)    |
| `tramp-ssm-aws-config-file`  | `nil`   | Config file for profile completion              |

`M-x tramp-ssm-clear-cache` forgets cached instance listings, e.g. after
launching new instances.

## How it works

The method runs `aws ssm start-session --profile USER --target ID` and talks to the remote `/bin/sh`. Multi-hop paths work, e.g.
`/ssm:prod@web1|sudo:root@web1:/etc/`.

`tramp-ssm-setup` installs two small advice functions (removed by `unload-feature`):

- `tramp-expand-args` (`:filter-args`) substitutes the resolved instance ID for `%h`, but only for `ssm` login arguments. TRAMP's
  connection-local `tramp-extra-expand-args` (used by the built-in Kubernetes method) can't do this, because it follows the *final* hop's
  method and so never applies to an `ssm` hop in front of `sudo`.
- `tramp-completion-handle-file-name-all-completions` (`:around`) lets host completion see which profile was typed before `@`.

## Development

```sh
make all    # byte-compile, package-lint, checkdoc, ERT
```

Tests use a stub `aws` script and need no AWS access.
