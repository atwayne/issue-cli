# PowerShell issue CLI

Import the module in your PowerShell profile (Windows PowerShell 5.1 or PowerShell 7):

```powershell
Import-Module 'D:\repos\github\issues-cli\issue.psm1'
```

The module defines `Invoke-Issue` and registers `issue` as its alias. It does not access the store until you invoke a get, list, or mutation command.

## Agent skill

The self-contained [issue-cli skill](./.github/skills/issue-cli/SKILL.md) assumes the CLI is ready to use. It covers issue-management commands, preserving bodies during updates, and pausing for interactive user guidance when a command errors. Copy the entire `issue-cli` folder into another repository's `.github\skills` directory or your agent's personal skills directory, retaining `issue-cli\SKILL.md`.

## Configuration

Copy `.env.example` to `.env` beside `issue.psm1` and set `ISSUE_ROOT`:

```dotenv
ISSUE_ROOT=D:\OneDrive\appdata\issue-cli\
```

Without `.env` or an `ISSUE_ROOT` entry, the default is `D:\OneDrive\appdata\issue-cli\`. Relative paths resolve against the script directory. Single or double quotes and comments are supported; backslashes are literal. Values are not executed or interpolated, and the script does not modify environment variables. Configuration is reread on each command.

## Commands

```powershell
issue help
issue new 'submit issue-cli' 'Implement the PowerShell issue CLI.'
issue create 'Improve search' "Support exact matches.`n`nKeep existing filters."
issue list
issue get 1
issue update 1 "# Fix login timeout`n`nRetry the expired request."
issue complete 1
issue done 2
issue delete 1
issue remove 2
issue del 2
```

`issue help` reads [HELP](./HELP) beside the module on each call and outputs all command usage, aliases, examples, configuration, output fields, and state rules without reading configuration or accessing the issue store. Keep both files together; missing or unreadable help files produce a terminating error. It accepts no additional arguments. See [AGENTS.md](./AGENTS.md) for agent-session instructions.

`issue get <issue-id>` returns one object containing index metadata plus a `body` string, with the generated header removed. It accepts only a positive integer ID, works for open, done, and deleted issues, and does not change metadata, timestamps, or files. Legacy body-only files are returned intact in `body`. Unknown IDs, missing files, damaged generated headers, and read failures produce terminating errors.

```powershell
$issue = issue get 1
$issue.title
$issue.body
issue update $issue.id ($issue.body + "`n`nConfirmed reproducible.")
issue get 1 | ConvertTo-Json
```

This replaces the previous full-Markdown string output. Mutation commands still return metadata only.

`issue list` accepts no additional arguments and displays active (`open`) issues as a table with columns in this order: `id`, `createdAt`, `title`. The displayed timestamp uses the computer's local time zone in `yyyy-MM-dd HH:mm:ss` format; stored timestamps remain UTC ISO 8601 strings. Done and deleted issues are excluded. An empty or uninitialized store outputs `No active issues.`. Listing uses the store lock without writing the index, timestamps, or bodies.

```text
id createdAt           title
-- ---------           -----
 1 2026-12-17 14:00:00 submit issue-cli
 2 2026-12-17 14:01:00 Improve search
```

Creation requires a title and body as two separate arguments. Quote each argument or pass a string variable. Titles must be non-empty single-line text containing a letter or digit; surrounding whitespace is trimmed. For multiline Markdown:

```powershell
$body = @'
# Fix login timeout

## Acceptance criteria
- Retry the expired request.
- Keep the user signed in.
'@

$created = issue new 'Fix login timeout' $body
issue update $created.id "$body`n- Show a useful error if retry fails."
issue done $created.id
```

Each mutation command returns one metadata object with `id`, `title`, `state`, `createdAt`, `updatedAt`, `completedAt`, `deletedAt`, and `bodyPath`. Newly written issues also have `bodyFormat: metadata-table-v1`. Agents can serialize results with `issue new 'Investigate timeout' 'Reproduce the failure.' | ConvertTo-Json`. Invalid arguments, unknown IDs, damaged indexes, missing bodies, and storage failures produce terminating errors without interactive prompts.

IDs are increasing positive integers and are not reused. The title is stored separately from the body. Updating replaces the body without changing the title or filename. New issues are `open`; completion changes them to `done`; deletion changes them to `deleted` without removing the Markdown. Updating a done issue preserves its state. Deleted issues cannot be updated or completed. Repeating completion or deletion leaves timestamps unchanged.

## Storage

```text
<ISSUE_ROOT>\
  index.json
  .issues.lock
  issues\
    1-2026-12-17-submit-issue-cli.md
    2-2026-12-17-improve-search.md
```

`index.json` contains a version, the next ID, and an `issues` array containing metadata only. Each `bodyPath` is relative to the root. Stored timestamps are UTC ISO 8601 strings. The index remains the source of truth; Markdown files contain a generated metadata table above the body:

```markdown
# HEAD
---

| Field | Value |
| --- | --- |
| Id | 1 |
| Title | submit issue-cli |
| State | Completed |
| CreatedAt | 2026-12-17 14:00:00 |
| UpdatedAt | 2026-12-17 14:05:00 |
| CompletedAt | 2026-12-17 14:05:00 |
| DeletedAt |  |

---

# BODY

Implement the PowerShell issue CLI.
```

Header fields are `Id`, `Title`, `State`, followed by all timestamps together: `CreatedAt`, `UpdatedAt`, `CompletedAt`, `DeletedAt`. `bodyPath` remains in index metadata and returned objects, not in the Markdown header. Header timestamps use local time in `yyyy-MM-dd HH:mm:ss` format. Table states are `Open`, `Completed`, and `Deleted`; the index keeps `open`, `done`, and `deleted`. Table values are escaped for Markdown. Creation, updates, completion, and deletion regenerate the header, preserving the body content verbatim after `# BODY`.

Pass only body content to create/update commands, not the generated header; use `(issue get <id>).body` to obtain existing content. Legacy body-only files are supported and gain a header on their next mutation. Earlier generated headers are still readable and adopt the new field order without `BodyPath` on their next mutation. The optional index field `bodyFormat: metadata-table-v1` distinguishes generated files from legacy bodies; an invalid generated header causes get/completion/deletion to fail rather than discard content. Repeating an already-completed/deleted command remains a no-op.

New filenames follow `<issue-id>-<yyyy-MM-dd>-<title-slug>.md`, using the UTC creation date. Slugs are Unicode-normalized and lowercased; runs of characters other than letters or digits become a single hyphen, with surrounding hyphens removed. For example, `submit issue-cli` becomes `1-2026-12-17-submit-issue-cli.md` for issue 1 created on that date. Existing `issues\<issue-id>.md` paths remain supported and are not renamed.

Commands serialize access using `.issues.lock` and wait up to 10 seconds for another command. Writes replace individual files atomically; a failed index write rolls back the body change. A process or machine crash between the body and index writes can still leave them inconsistent. The lock file remains on disk but is unlocked when the command exits.
