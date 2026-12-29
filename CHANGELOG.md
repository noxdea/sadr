# Changelog

## Unreleased

- Start a language server whose command has no arguments without a shell. A path with a space failed, and shell syntax ran
- Raise `Sadr::Error` for a server value that lacks a property or for a semantic token edit that is no object. `KeyError` and `NoMethodError` reached the caller, and the client kept asking for the same delta

## 0.2.2 - 2026-12-28

- Add requests for edits before saving, for document colors and their presentations, and for resolving workspace symbols
- Treat a `null` property in a response or in diagnostics as absent. Servers that write `"command": null` or `"severity": null` lost the whole response.

## 0.2.1 - 2026-12-24

- Add declaration, on-type formatting, and inlay hint resolution requests
- Track capabilities registered by the server and match changed files against its watchers
- Add workspace folder changes
- Add requests and notifications for created, renamed, and deleted files, and match paths against the server's filters
- Synchronize incremental changes without indexing the whole document
- Break lines only at LSP line endings and clamp positions past the last line
- Accept call hierarchy ranges outside the reported item range and unsorted semantic token edits
- Read deeply nested selection ranges without dropping the connection
- Request full semantic tokens after a rejected delta
- Renew the restart budget on start and after three minutes of stable running
- Send `shutdown` and `exit` without parameters and close a document before opening it again
- Answer `null` for configuration sections below a scalar value

## 0.2.0 - 2026-09-16

- Add document highlights, folding ranges, selection ranges, and rename preparation
- Add call and type hierarchy preparation and navigation, document links and resolution, and linked editing ranges
- Add range formatting and workspace configuration and watched-file notifications
- Validate all new request results and advertise their client capabilities

## 0.1.0 - 2026-09-16

- Initial release
