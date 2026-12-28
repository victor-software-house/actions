#!/bin/sh
#MISE description="This repository's own checks"
#MISE depends=["check:build-scope", "check:catalog", "check:docs-probes", "check:internal-pins", "check:mise-pins", "check:mise-prepare", "check:mise-version", "check:nu", "check:runners", "check:policy", "check:render", "check:rust-actions", "check:swift-linux", "check:template-on"]
# check:repo depends on this task, so it stays a file. A repository lists its
# own checks in depends, each a task that runs one tool; the dependencies run
# in parallel. A starter: the template writes this file once and never
# rewrites it.
