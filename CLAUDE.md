# Project workflow rules

## Always run code review after non-trivial additions

After landing any new module, class, view, or substantial refactor — delegate
to the `oh-my-claudecode:code-reviewer` agent before reporting completion.
The user shouldn't have to ask for review.

Skip the review only for:
- Single-line tweaks (whitespace, typo, comment-only)
- Build-config edits with no behaviour change
- Reverting a known-bad change
