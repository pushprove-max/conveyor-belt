# SPDX-License-Identifier: Apache-2.0
"""The effort that ends an Antigravity model name (gemini-4-neon-xhigh), for the Foreman driver (foreman/antigravity.py)
and the Board's Chat reader, which also sends this file to a build host: keep it standard library alone. The shell reads
the same rule in agyeffortsuffix() (lib/agy.sh)."""
import re

EFFORT_SUFFIX = re.compile(r".+-(minimal|low|medium|high|xhigh|max)$")
