#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
cargo run --quiet --locked --package xtask -- no-comments
