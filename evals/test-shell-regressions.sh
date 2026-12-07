#!/usr/bin/env bash
# Ported to tests/test_retrieval.sh (mocked REST fixtures). Kept as a wrapper.
exec bash "$(cd "$(dirname "$0")/.." && pwd)/tests/test_retrieval.sh" "$@"
