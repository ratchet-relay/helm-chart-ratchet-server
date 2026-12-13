## What changed

<!-- What the change does and why. Name the issue it resolves, as "Fixes" followed by its number. -->

## How it was tested

<!-- The checks and tests run (helm lint, helm-unittest, kubeconform, the e2e on kind or another cluster), and their versions. -->

## Checklist

- [ ] `helm lint --strict` is clean with every values file in `ci/`, and shellcheck is clean.
- [ ] helm-unittest covers the change, including values that must be refused.
- [ ] Nothing in the chart is tied to one cloud: platform settings come in through values.
- [ ] No private key or KEK is readable by another node's pod, or written anywhere but its own volume.
- [ ] The README says what changed for operators.
