#!/bin/bash
# Thin wrapper: the implementation lives in git-diff.py.
exec /usr/bin/env python3 "$(dirname "$(realpath "$0")")/git-diff.py" "$@"
