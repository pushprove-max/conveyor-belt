# Guard rules

- A guard reads a command, a patch or a Markdown text by an allowlist. It accepts only the shapes it fully parses.
  It refuses all other shapes and names the line. Never add one more shape to let a case through.
- Test each guard with quotes, a heredoc, a pipe, a second command after `;` or `&&`, and a path with `..`.
- Check that a path is inside the allowed folder when you open it, not before. Open it so that a symlink cannot move
  it out. Test a symlink to a file outside and a symlink that changes after the check.
- A Markdown reader takes a heading only from its own line, outside a code fence and a quote. Test a heading in a
  fence, in a quote, and two headings with the same name.
- A fix to a command reader tests the shape both ways: one command that files and must be checked, and one that only prints or stores the same text and must pass.
