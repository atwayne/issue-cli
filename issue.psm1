$script:IssueCliDirectory = $PSScriptRoot

function Invoke-Issue {
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)]
        [ValidateSet('new', 'create', 'delete', 'remove', 'del', 'update', 'complete', 'done', 'help', 'list', 'get')]
        [string] $Command,

        [Parameter(Position = 1)]
        [Alias('IssueIdOrBody')]
        [string] $IssueIdOrTitle,

        [Parameter(Position = 2)]
        [string] $Body
    )

    Set-StrictMode -Version 2.0
    $ErrorActionPreference = 'Stop'

    function Write-IssueFile {
        param([string] $Path, [string] $Content)

        $temporaryPath = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
        try {
            [System.IO.File]::WriteAllText($temporaryPath, $Content, [System.Text.UTF8Encoding]::new($false))
            if ([System.IO.File]::Exists($Path)) {
                [System.IO.File]::Replace($temporaryPath, $Path, [NullString]::Value)
            }
            else {
                [System.IO.File]::Move($temporaryPath, $Path)
            }
        }
        finally {
            if ([System.IO.File]::Exists($temporaryPath)) {
                [System.IO.File]::Delete($temporaryPath)
            }
        }
    }

    function Format-IssueTimestamp {
        param([ValidateNotNullOrEmpty()][string] $Timestamp)

        $date = [DateTimeOffset]::Parse($Timestamp, [Globalization.CultureInfo]::InvariantCulture)
        $date.LocalDateTime.ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
    }

    function Format-IssueMarkdown {
        param([psobject] $Issue, [string] $Content)

        $stateLabels = @{ open = 'Open'; done = 'Completed'; deleted = 'Deleted' }
        $metadata = [ordered] @{
            Id = $Issue.id
            Title = $Issue.title
            State = $stateLabels[$Issue.state]
            CreatedAt = Format-IssueTimestamp $Issue.createdAt
            UpdatedAt = Format-IssueTimestamp $Issue.updatedAt
            CompletedAt = if ($null -ne $Issue.completedAt) { Format-IssueTimestamp $Issue.completedAt } else { '' }
            DeletedAt = if ($null -ne $Issue.deletedAt) { Format-IssueTimestamp $Issue.deletedAt } else { '' }
        }
        $lines = @('# HEAD', '---', '', '| Field | Value |', '| --- | --- |')
        foreach ($entry in $metadata.GetEnumerator()) {
            $value = [System.Net.WebUtility]::HtmlEncode([string] $entry.Value).Replace('|', '&#124;').Replace('`', '&#96;')
            $value = $value -replace '\r\n|\r|\n', '<br>'
            $lines += "| $($entry.Key) | $value |"
        }
        $lines += @('', '---', '', '# BODY', '')
        ($lines -join [Environment]::NewLine) + [Environment]::NewLine + $Content
    }

    function Get-IssueBody {
        param([psobject] $Issue, [string] $Markdown)

        if ($null -eq $Issue.PSObject.Properties['bodyFormat']) {
            return $Markdown
        }
        $header = [regex]::Match($Markdown, '\A# HEAD\r?\n---\r?\n[\s\S]*?\r?\n---\r?\n\r?\n# BODY\r?\n\r?\n')
        if (-not $header.Success) {
            throw "Invalid metadata header for issue $($Issue.id) in '$($Issue.bodyPath)'."
        }
        $Markdown.Substring($header.Length)
    }

    if ([string]::IsNullOrWhiteSpace($Command)) {
        throw 'Usage: issue list | issue get <id> | issue new <title> <body> | issue update <id> <body> | issue delete <id> | issue done <id>. Run issue help for full usage.'
    }

    if ($Command -eq 'help') {
        if ($PSBoundParameters.ContainsKey('IssueIdOrTitle') -or $PSBoundParameters.ContainsKey('Body')) {
            throw 'Usage: issue help. Help does not accept an issue ID, title, or body.'
        }
        $helpPath = Join-Path $script:IssueCliDirectory 'HELP'
        return [System.IO.File]::ReadAllText($helpPath)
    }

    $isCreate = $Command -in @('new', 'create')
    $isUpdate = $Command -eq 'update'
    $isDelete = $Command -in @('delete', 'remove', 'del')
    $isList = $Command -eq 'list'
    $isGet = $Command -eq 'get'
    if ($isCreate) {
        if ([string]::IsNullOrWhiteSpace($IssueIdOrTitle) -or [string]::IsNullOrWhiteSpace($Body)) {
            throw 'Usage: issue new <title> <body>. Quote the non-empty title and body as separate arguments.'
        }
        $title = $IssueIdOrTitle.Trim()
        if ($title -match '[\r\n]') {
            throw 'An issue title must be a single line.'
        }
        $titleSlug = ($title.Normalize().ToLowerInvariant() -replace '[^\p{L}\p{Nd}]+', '-').Trim('-')
        if ($titleSlug.Length -eq 0) {
            throw 'An issue title must contain a letter or digit for its filename.'
        }
    }
    elseif ($isList) {
        if ($PSBoundParameters.ContainsKey('IssueIdOrTitle') -or $PSBoundParameters.ContainsKey('Body')) {
            throw 'Usage: issue list. List does not accept an issue ID, title, or body.'
        }
    }
    else {
        $issueId = 0
        if (-not [int]::TryParse($IssueIdOrTitle, [ref] $issueId) -or $issueId -lt 1) {
            throw 'An issue ID must be a positive integer.'
        }
        if ($isUpdate -and [string]::IsNullOrWhiteSpace($Body)) {
            throw 'Usage: issue update <id> <body>. The body must not be empty.'
        }
        if (-not $isUpdate -and $PSBoundParameters.ContainsKey('Body')) {
            throw 'Get, delete, and complete commands accept only an issue ID.'
        }
    }

    $root = 'D:\OneDrive\appdata\issue-cli\'
    $envPath = Join-Path $script:IssueCliDirectory '.env'
    if ([System.IO.File]::Exists($envPath)) {
        $lineNumber = 0
        foreach ($line in [System.IO.File]::ReadAllLines($envPath)) {
            $lineNumber++
            $entry = $line.Trim()
            if ($entry.Length -eq 0 -or $entry.StartsWith('#')) {
                continue
            }
            if ($entry -notmatch '^(?:export\s+)?(?<name>[A-Za-z_][A-Za-z0-9_]*)\s*=\s*(?<value>.*)$') {
                throw "Invalid .env entry at ${envPath}:$lineNumber."
            }
            if ($Matches['name'] -cne 'ISSUE_ROOT') {
                continue
            }
            $value = $Matches['value'].Trim()
            if ($value.StartsWith('"') -or $value.StartsWith("'")) {
                if ($value -notmatch '^(?<quote>["''])(?<value>.*?)\k<quote>\s*(?:#.*)?$') {
                    throw "Invalid quoted ISSUE_ROOT at ${envPath}:$lineNumber."
                }
                $value = $Matches['value']
            }
            else {
                $value = ($value -replace '\s+#.*$', '').Trim()
            }
            if ([string]::IsNullOrWhiteSpace($value)) {
                throw "ISSUE_ROOT must not be empty at ${envPath}:$lineNumber."
            }
            $root = $value
        }
    }
    if (-not [System.IO.Path]::IsPathRooted($root)) {
        $root = Join-Path $script:IssueCliDirectory $root
    }
    $root = [System.IO.Path]::GetFullPath($root)
    [void] [System.IO.Directory]::CreateDirectory($root)
    $indexPath = Join-Path $root 'index.json'
    $lockPath = Join-Path $root '.issues.lock'
    $lock = $null
    $deadline = [DateTime]::UtcNow.AddSeconds(10)

    try {
        while ($null -eq $lock) {
            try {
                $lock = [System.IO.File]::Open(
                    $lockPath,
                    [System.IO.FileMode]::OpenOrCreate,
                    [System.IO.FileAccess]::ReadWrite,
                    [System.IO.FileShare]::None
                )
            }
            catch [System.IO.IOException] {
                $errorCode = $_.Exception.GetBaseException().HResult -band 0xffff
                if ($errorCode -notin @(32, 33)) {
                    throw
                }
                if ([DateTime]::UtcNow -ge $deadline) {
                    throw "Timed out waiting for the issue store lock at '$lockPath'."
                }
                Start-Sleep -Milliseconds 100
            }
        }

        if ([System.IO.File]::Exists($indexPath)) {
            $index = [System.IO.File]::ReadAllText($indexPath) | ConvertFrom-Json -ErrorAction Stop
            if ($null -eq $index -or
                $null -eq $index.PSObject.Properties['version'] -or $index.version -ne 1 -or
                $null -eq $index.PSObject.Properties['nextId'] -or
                ($index.nextId -isnot [int] -and $index.nextId -isnot [long]) -or
                $index.nextId -lt 1 -or $index.nextId -gt [int]::MaxValue -or
                $null -eq $index.PSObject.Properties['issues'] -or $index.issues -isnot [array]) {
                throw "Invalid issue index schema at '$indexPath'."
            }
        }
        else {
            if ($isList) {
                return 'No active issues.'
            }
            if (-not $isCreate) {
                throw "Issue $issueId does not exist."
            }
            $index = [pscustomobject] @{
                version = 1
                nextId = 1
                issues = @()
            }
        }

        $seenIds = @{}
        foreach ($item in $index.issues) {
            foreach ($property in @('id', 'title', 'state', 'createdAt', 'updatedAt', 'completedAt', 'deletedAt', 'bodyPath')) {
                if ($null -eq $item -or $null -eq $item.PSObject.Properties[$property]) {
                    throw "An issue is missing '$property' in '$indexPath'."
                }
            }
            $bodyPathPattern = '^issues\\' + [regex]::Escape([string] $item.id) +
                '(?:\.md|-\d{4}-\d{2}-\d{2}-[\p{L}\p{Nd}]+(?:-[\p{L}\p{Nd}]+)*\.md)$'
            if (($item.id -isnot [int] -and $item.id -isnot [long]) -or
                $item.id -lt 1 -or $item.id -ge $index.nextId -or
                $seenIds.ContainsKey([int] $item.id) -or $item.state -notin @('open', 'done', 'deleted') -or
                $item.bodyPath -isnot [string] -or $item.bodyPath -cnotmatch $bodyPathPattern) {
                throw "Invalid issue metadata in '$indexPath'."
            }
            if ($null -ne $item.PSObject.Properties['bodyFormat'] -and $item.bodyFormat -cne 'metadata-table-v1') {
                throw "Unsupported body format for issue $($item.id) in '$indexPath'."
            }
            $item.id = [int] $item.id
            $seenIds[$item.id] = $true
            foreach ($property in @('createdAt', 'updatedAt', 'completedAt', 'deletedAt')) {
                if ($item.$property -is [DateTime]) {
                    $item.$property = $item.$property.ToUniversalTime().ToString('o')
                }
            }
        }
        $index.nextId = [int] $index.nextId

        if ($isList) {
            $activeIssues = @($index.issues | Where-Object { $_.state -eq 'open' })
            if ($activeIssues.Count -eq 0) {
                return 'No active issues.'
            }
            $rows = foreach ($activeIssue in $activeIssues) {
                [pscustomobject] @{
                    id = $activeIssue.id
                    createdAt = Format-IssueTimestamp $activeIssue.createdAt
                    title = $activeIssue.title
                }
            }
            $rows | Format-Table -Property id, createdAt, title -AutoSize -Wrap
            return
        }

        $now = [DateTime]::UtcNow.ToString('o')
        if ($isCreate) {
            if ($index.nextId -eq [int]::MaxValue) {
                throw 'The issue store has exhausted its numeric IDs.'
            }
            $issue = [pscustomobject] @{
                id = $index.nextId
                title = $title
                state = 'open'
                createdAt = $now
                updatedAt = $now
                completedAt = $null
                deletedAt = $null
                bodyPath = "issues\$($index.nextId)-$($now.Substring(0, 10))-$titleSlug.md"
            }
            $index.nextId++
            $index.issues = @($index.issues) + $issue
        }
        else {
            $issue = $index.issues | Where-Object { $_.id -eq $issueId } | Select-Object -First 1
            if ($null -eq $issue) {
                throw "Issue $issueId does not exist."
            }
            if ($issue.state -eq 'deleted' -and -not $isDelete -and -not $isGet) {
                throw "Issue $issueId is deleted and cannot be changed."
            }
        }

        $bodyPath = Join-Path $root $issue.bodyPath
        if (-not $isCreate -and -not [System.IO.File]::Exists($bodyPath)) {
            throw "The body file for issue $($issue.id) is missing: '$bodyPath'."
        }
        if ($isGet) {
            $markdown = [System.IO.File]::ReadAllText($bodyPath)
            $bodyContent = Get-IssueBody -Issue $issue -Markdown $markdown
            $result = $issue | Select-Object -Property *
            $result | Add-Member -NotePropertyName body -NotePropertyValue $bodyContent -Force
            return $result
        }
        if (($isDelete -and $issue.state -eq 'deleted') -or
            (-not $isCreate -and -not $isUpdate -and -not $isDelete -and $issue.state -eq 'done')) {
            return $issue
        }

        if ($isDelete) {
            $issue.state = 'deleted'
            $issue.deletedAt = $now
        }
        elseif (-not $isCreate -and -not $isUpdate) {
            $issue.state = 'done'
            $issue.completedAt = $now
        }
        $issue.updatedAt = $now

        $previousBody = $null
        if (-not $isCreate) {
            $previousBody = [System.IO.File]::ReadAllText($bodyPath)
            if (-not $isUpdate) {
                $Body = Get-IssueBody -Issue $issue -Markdown $previousBody
            }
        }
        $issue | Add-Member -NotePropertyName bodyFormat -NotePropertyValue 'metadata-table-v1' -Force
        $markdown = Format-IssueMarkdown -Issue $issue -Content $Body
        $indexJson = ConvertTo-Json -InputObject $index -Depth 10
        $bodyWritten = $false
        try {
            if ($isCreate) {
                [void] [System.IO.Directory]::CreateDirectory((Split-Path -Parent $bodyPath))
                if ([System.IO.File]::Exists($bodyPath)) {
                    throw "Refusing to overwrite an unindexed body file at '$bodyPath'."
                }
            }
            Write-IssueFile -Path $bodyPath -Content $markdown
            $bodyWritten = $true
            Write-IssueFile -Path $indexPath -Content ($indexJson + [Environment]::NewLine)
        }
        catch {
            $writeError = $_
            if ($bodyWritten) {
                try {
                    if ($isCreate) {
                        [System.IO.File]::Delete($bodyPath)
                    }
                    else {
                        Write-IssueFile -Path $bodyPath -Content $previousBody
                    }
                }
                catch {
                    throw "Failed to save issue $($issue.id): $($writeError.Exception.Message) Body rollback also failed: $($_.Exception.Message)"
                }
            }
            throw $writeError
        }
        $issue
    }
    finally {
        if ($null -ne $lock) {
            $lock.Dispose()
        }
    }
}

Set-Alias -Name issue -Value Invoke-Issue
