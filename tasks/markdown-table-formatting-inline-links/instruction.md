# Format Markdown Table and Convert Links to Reference Style

Fix the formatting of the Markdown table in `/app/README.md` so it is humanly readable and the column widths are equal across the first six columns (all columns except the last `Notes` column, where content is longer).

In the first column, replace the inline Markdown links (`[Model](https://...)`) with reference-style links (for example, `**[Kimi 2.7 code][1]**` or `**Kimi 2.7 code** [1]`) with corresponding link definitions (`[1]: https://...`, `[2]: https://...`, etc.) at the bottom of `/app/README.md`.

Preserve all table data, URLs, and the rest of `/app/README.md`.
