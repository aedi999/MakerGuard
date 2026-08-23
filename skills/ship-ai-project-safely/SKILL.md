---
name: ship-ai-project-safely
description: "Preflight a local project before development, diagnose Windows host, npm dependency, text encoding, line-ending, non-ASCII path, and PowerShell quoting/argv risks with deterministic read-only probes, match a MakerGuard JSON report to exact resolution contexts, or render a complete CodexTask handoff for a developer's own Codex on Windows. Use when a user wants to settle environment, dependency, UTF-8, LF/CRLF, or PowerShell argument risks before coding; asks why a local project cannot run; wants problem-specific resolution guidance without MakerGuard executing it; or asks to inspect, repair, build, preview, deliver, or release a project."
---

# Ship AI Projects Safely

## Current status

Use V1.8-B1-R0 before development to decide whether the local project is READY, needs explicit decisions, needs preparation actions, or is blocked. Use V1.7-B1-D3 after files exist or when diagnosing a failure: inspect broader host identity, dependency metadata, safe text bytes, and PowerShell AST risks. V1.9-B1-C0a gates both public outputs against the source-qualified registry and cross-field semantics before rendering. V1.9-B1-C0b explains every registered code and legal emission context through a read-only resolution catalog. V1.9-B1-F0 matches every occurrence in one existing MakerGuard JSON report to the exact C0b contexts without reading the project. V1.10-B1-CW0 renders the same complete result as a copy-ready CodexTask for a developer's own Codex on Windows. Use DeveloperText only when a developer needs local PowerShell file and line locations.

Read only allowlisted code/config text within fixed budgets. Do not read `.env`, secrets, private logs, databases, backups, dependency/build output, or other excluded content. Never emit source text. Keep project file paths anonymous in Text and Json; emit sanitized project-relative paths only after the user explicitly selects DeveloperText. Do not follow reparse points. Do not access the network, install dependencies, execute project code, start services, connect to remote systems, or make releases.

Keep implicit invocation disabled until later diagnostic blocks reach their acceptance gates.
Do not treat C0a registry actions, C0b automation candidates, F0 matches, or a CW0 handoff as executable repairs. MakerGuard keeps `executionAvailability=NOT_IMPLEMENTED`. Delegate concrete commands and execution to the target project's Codex only after it re-collects current evidence, reads applicable project rules, drafts the required approval, and receives authorization. Do not build C0c tutorials or an F1 repair executor as part of this skill's current product line.

## Run the R0 preflight before development

1. Resolve the directory containing this SKILL.md.
2. Run `scripts/invoke-preflight.ps1` in PowerShell 7 with `-ProjectPath <absolute-directory>`.
3. Select `-ProjectType Generic|NodeNpm|PowerShell|NodeNpmPowerShell`, `-TargetPlatform Windows|CrossPlatform`, and `-LineEndingPolicy LF|CRLF`. Leave a value as Unspecified only when the developer still needs to decide it.
4. Use `-Format Text` for a fixed plain-language preparation list or `-Format Json` for output gated by `assets/preflight-report.schema.json`, `assets/diagnostic-registry.v1.json`, and `scripts/validate-diagnostic-protocol.ps1`.
5. Treat exit code 0 as READY/CONTINUE, 1 as ACTIONS_REQUIRED, DECISIONS_REQUIRED, or BLOCKED with HOLD, and 2 as an invocation or internal failure.
6. Do not execute the preparation plan automatically. Creating configuration, installing dependencies, or changing the host requires a separately approved implementation block.
7. Treat R0 as a root-baseline check, not proof of every later EditorConfig/Git attribute override or every project file. Run D2/D3 after development artifacts exist.

Example:

```powershell
$preflightParameters = @{
    ProjectPath = 'D:\project'
    ProjectType = 'NodeNpmPowerShell'
    TargetPlatform = 'CrossPlatform'
    LineEndingPolicy = 'LF'
    Format = 'Json'
}
& 'C:\path\to\ship-ai-project-safely\scripts\invoke-preflight.ps1' @preflightParameters
```

## Run the D1+D2+D3 diagnostic

1. Resolve the directory containing this SKILL.md.
2. Run `scripts/invoke-diagnostics.ps1` in PowerShell 7 with `-ProjectPath <absolute-directory>`.
3. Use `-Format Text` for a plain-language summary, `-Format Json` for protocol-gated structured evidence, or `-Format DeveloperText` for local D3 relative paths, line and column locations, explanations, and safe actions.
4. Warn that DeveloperText contains project-relative paths and must be reviewed before sharing. It never permits source text or the absolute project root.
5. Treat exit code 0 as no blocking D1/D2/D3 finding, 1 as diagnosed issues with HOLD, and 2 as a diagnostic invocation failure.
6. Never reinterpret exit code 1 as a broken diagnostic tool; read its findings first.
7. Enforce the D1/D2 budgets plus the D3 limits: 2,000 PowerShell candidates, 1 MiB per script, 32 MiB total script bytes, 250,000 AST nodes, 200 shell issue records, and 1 MiB total DeveloperText output.

Example:

```powershell
$diagnosticParameters = @{
    ProjectPath = 'D:\project'
    Format = 'DeveloperText'
}
& 'C:\path\to\ship-ai-project-safely\scripts\invoke-diagnostics.ps1' @diagnosticParameters
```

Treat D3 as high-confidence static analysis, not proof of runtime values. It parses PowerShell files without executing them. It recognizes nested pwsh/cmd/bash command strings from PowerShell, but does not fully parse .cmd/.bat/.sh files or package.json scripts; reserve those for D4.

## Query the C0b resolution catalog

1. Take the exact `sourceSurface` and `code` from a gated R0 or D1/D2/D3 result.
2. Run `scripts/get-resolution-guidance.ps1` with `-SourceSurface <value>`, `-Code <value>`, and `-Format Text|Json`.
3. Do not pass a project path. The query reads only `assets/diagnostic-registry.v1.json`, `assets/resolution-catalog.v1.json`, and their schemas.
4. Treat exit code 0 as a successful knowledge lookup, not proof that the project is fixed. Unknown input, schema failure, or internal failure uses exit code 2.
5. If `selectionStatus` is `CONTEXT_REQUIRED`, preserve every returned context. C0b has not read the project and must not choose or merge the variants.
6. Interpret `USER_DECISION_REQUIRED`, `MANUAL_REQUIRED`, `AUTOMATION_CANDIDATE`, and `UNSUPPORTED` literally. `AUTOMATION_CANDIDATE` is future eligibility only.
7. Stop when version evidence is missing, conflicting, cross-major, untrusted, or unverifiable. Never infer a newest version or automatically upgrade or downgrade.
8. C0b guidance contains closed intent IDs and non-command prose only. Concrete commands, URLs, installation steps, project-specific ordering, and execution remain outside this block.

Example:

```powershell
$guidanceParameters = @{
    SourceSurface = 'DIAGNOSTIC_CODE'
    Code = 'SHELL.INVOKE_EXPRESSION'
    Format = 'Json'
}
& 'C:\path\to\ship-ai-project-safely\scripts\get-resolution-guidance.ps1' @guidanceParameters
```

The C0b loop is turn-based: one registered-code query, no automatic retry, a 120-second cap, GREEN read-only permissions, zero network and external cost, schema plus semantic verification, and no state change for repeated identical input.

## Match a complete report or hand it to Codex for Windows

1. Obtain one existing Json result from `scripts/invoke-preflight.ps1` or `scripts/invoke-diagnostics.ps1`, including a typed invocation-error result when the producer exits 2.
2. Save the exact JSON as a strict UTF-8 file without a BOM. Do not use a secret-bearing filename or directory.
3. Run `scripts/match-resolution-contexts.ps1` with `-SourceReportPath <absolute-json-file>` and `-Format Text|Json|CodexTask`.
4. Treat exit code 0 as successful report validation and exact context matching only. It does not mean the source project is ready or fixed. Invalid path, bytes, JSON, protocol, registry, catalog, schema, or semantics use exit code 2; F0 never uses exit code 1.
5. Preserve every `sourceOccurrence`. Preflight checks and actions remain distinct even when they share a code. Repeated diagnostic findings remain separate occurrences while reusing the same `contextId`.
6. Preserve every returned context, code definition, referenced action, and treatment. Do not drop, merge, rank, recommend, or generate an execution order.
7. Accept an empty match set for a valid diagnostic report with no findings; interpret it as `overallRequirement=NONE`, not as a matcher failure.
8. Treat `selectionId` and SHA-256 fields as deterministic byte bindings, not signatures or proof of authorship, freshness, environment, or current project state.
9. Do not open the target project while matching. Re-collect evidence before any later execution decision.
10. Select `CodexTask` when the user wants another Codex to take over. Give that CodexTask the target project path separately; never add the path to the MakerGuard source report or handoff.
11. Treat the CodexTask as a problem-and-prescription handoff, not an approval. Require the target Codex to read its own `AGENTS.md`, separate verified facts from inference and unknowns, draft a versioned plan, obtain authorization, execute, verify, and report.
12. Keep the target loop turn-based with at most three modification-and-reverification rounds. Stop on unchanged failure without new evidence, missing version or rollback evidence, privacy risk, or scope drift.

Example:

```powershell
$matchParameters = @{
    SourceReportPath = 'D:\reports\maker-guard-report.json'
    Format = 'CodexTask'
}
& 'C:\path\to\ship-ai-project-safely\scripts\match-resolution-contexts.ps1' @matchParameters
```

F0/CW0 reads one source report plus the trusted registry, catalog, and schemas. It rejects UNC or mapped paths, reparse points, alternate data streams, obvious sensitive paths, duplicate JSON members, BOM or invalid UTF-8, oversized input, and any report that does not have exactly one valid MakerGuard protocol identity. CodexTask preserves all occurrences and treatments, includes no source free text or project path, and fails rather than truncating when the output budget cannot hold the complete handoff.

## Apply the contract

1. Separate lifecycle phase from disposition.
2. Default to inspect-only mode.
3. Use deterministic evidence before model interpretation.
4. Require a version-bound approval before any local mutation or project-code execution.
5. Verify with independent evidence before assigning GO.
6. Stop on scope drift, insufficient evidence, repeated unchanged failure, missing recovery conditions, or privacy risk.

## Read the references

- Read references/core-contract.md for phases, dispositions, transitions, budgets, and approval rules.
- Read references/error-taxonomy.md when defining or reviewing a failure rule.
- Read references/safety-boundaries.md before assigning risk, collecting evidence, or proposing execution.

## Use the machine contracts

- Treat assets/state-machine.v1.json as the normative lifecycle definition.
- Validate records against the matching schema in assets.
- Validate V1.8-B1-R0 JSON output against assets/preflight-report.schema.json.
- Validate V1.7-B1-D3 JSON output against assets/diagnostic-report.schema.json.
- Treat assets/diagnostic-registry.v1.json as the C0a authority for existing codes, actions, and legal emission contexts; validate it with assets/diagnostic-registry.schema.json.
- Gate success and typed invocation-error objects with scripts/validate-diagnostic-protocol.ps1 before rendering; invocation errors use assets/diagnostic-invocation-error.schema.json.
- Treat assets/resolution-catalog.v1.json as the C0b authority for 218 code explanations, 30 action explanations, reusable treatment definitions, and 269 exact context bindings; validate it with assets/resolution-catalog.schema.json and scripts/validate-resolution-catalog.ps1.
- Validate every C0b Text or Json producer object against assets/resolution-guidance-report.schema.json and the semantic catalog gate before rendering.
- Match a complete source report with scripts/match-resolution-contexts.ps1; validate its producer object against assets/resolution-context-match-report.schema.json and scripts/validate-resolution-context-match.ps1 before rendering Text, Json, or CodexTask.
- Reject additional fields rather than persisting unknown output.

## Enforce hard stops

- Do not move from HOLD to EXECUTE.
- Do not retry the same failure fingerprint without new evidence.
- Do not exceed three attempts or one concurrent action.
- Do not incur external cost.
- Do not claim OS-level isolation in trusted-local mode.
- Do not assign GO from Agent prose or runner self-report.
