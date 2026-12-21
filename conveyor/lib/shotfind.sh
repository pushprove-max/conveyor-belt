# SPDX-License-Identifier: Apache-2.0
# The images in a folder, by path, each ended by a NUL: no link, and no folder under a link, is followed.
shotfind() { find "$1" -type f \( -iname '*.png' -o -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.gif' -o -iname '*.webp' \) -print0 | LC_ALL=C sort -z; } # <folder>
