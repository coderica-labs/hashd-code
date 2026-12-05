# Notion pages

Use `@notion:<page address or id>` in a reference-enabled input to read one
Notion page into the preview and the planning capture. The connector only
reads: it makes no create, update, comment or other write call.

Sign in with your own Notion token. Every Notion account is stored for
`notion.so`, so there is no site to choose and no project setting to set:

```bash
hashd connector login notion
```

Either kind of token works, and both are sent the same way:

- an internal connection's token, which reads the pages shared with that
  connection (share each page, or a parent page, with the connection in Notion);
- a personal access token, which reads what you can see in Notion.

## References

- a page id: 32 hex characters, with or without dashes;
- a page address on `notion.so`, `www.notion.so`, `app.notion.com` or
  `<workspace>.notion.site` whose last path segment ends in the page id, with
  or without dashes, such as
  `https://app.notion.com/p/1a2b3c4d5e6f4a7b8c9d0e1f2a3b4c5d` (the form Notion
  gives a page's address in since June 2026) or
  `https://www.notion.so/acme/Pitch-1a2b3c4d5e6f4a7b8c9d0e1f2a3b4c5d`. A query
  such as `?source=copy_link` and a `#` fragment are accepted and ignored.
  Other hosts are refused.

A page is read with `GET /v1/pages/{id}` (title, address, edit time) and
`GET /v1/pages/{id}/markdown` (content). The readable copy starts with a short
header (title, page id, address, last edit time) followed by the Markdown as
Notion gives it. Both raw responses are kept beside it.

A page Notion answers "not found" for is refused with a message saying it may
not exist or may not be shared with this sign-in: Notion gives the same answer
for both.

## Tools

The read-only `notion_get_page` tool reads one page by its address, its id or
its `@notion:` form, live, through the same path as a reference read and
writing the same cache files, and answers failures, in the reference's own
words, as an `Error:` result. The connector declares no write tools.

## Limits

- Sub-pages and linked pages stay as the title and address Notion gives. They
  are not read.
- Files and images stay as the addresses Notion gives and are not downloaded.
  Notion-hosted file addresses stop working after one hour.
- When Notion says it left content out (`truncated`), could not render a block
  (`unknown_block_ids`) or warns about the content, the header lists each one
  under "Not fully rendered". hashd does not fetch the missing blocks.
- A page's recorded version is its `last_edited_time`, and the stored-copy
  check reads that time live and reports the page as changed when it differs.
  Notion rounds the time to the minute, so an edit in the same minute as the
  capture is not seen. A page Notion answers "not found" for is reported as not
  accessible, in the reference's own words.

Official references: [retrieve a page](https://developers.notion.com/reference/retrieve-a-page),
[retrieve a page as Markdown](https://developers.notion.com/reference/retrieve-page-markdown),
[authorization](https://developers.notion.com/docs/authorization).

Live suite: set `HASHD_LIVE_NOTION=1` and the settings listed at the top of
`tests/live/test_live_notion.py`, then run
`uv run --project packages/hashd-connector-notion --group dev pytest packages/hashd-connector-notion/tests/live -v`.
