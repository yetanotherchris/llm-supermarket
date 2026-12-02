# Add Repository Links to Markdown Table

Update `/app/README.md` so the table in the `## CLI task` section has Markdown hyperlinks in the first column pointing to the matching repository URL from `/app/repos.json`.

Notes:
- Some repository names start with `rclone-encrypt-test` or `rclone-encrypt-` rather than `cli-` (all rows in this `## CLI task` section are CLI testing tasks).
- Only add links for rows that have a matching repository in `/app/repos.json`.
- Ensure the Markdown table is formatted so it is humanly readable, with aligned column widths for all columns except the last column (`Notes`).
- Keep the rest of `/app/README.md` intact.
