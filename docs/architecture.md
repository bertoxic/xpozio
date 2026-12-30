# Architecture

Xpozio runs as a single Flutter Windows desktop process. Dart owns provider transport, task orchestration and durable state. The Windows runner exposes a narrow native channel for operator desktop observations and hardware metrics. Agent tools operate on a run's explicitly selected source snapshots and on reports owned by that run.

```mermaid
flowchart LR
    User --> UI[Flutter command center]
    UI --> Runtime[Task runtime]
    UI --> Sources[User-directed ingestion]
    Runtime --> Provider[Ollama / compatible model API]
    Runtime --> Gateway[Validated tool gateway]
    Gateway --> DB[(SQLite sources, events, evidence and reports)]
    Runtime --> DB
    Sources --> DB
    UI --> Windows[Windows observation channel]
```

The model submits a bounded JSON action. The action schema requires the fields for the selected tool, and the gateway independently validates tool identity, run-scoped permissions, arguments, and resource limits. Source text enters the model context as untrusted data. Page capture, native desktop observations, provider configuration, and file exports start in the UI. A model receives the run objective and bounded observations. Remote inference requires run-specific consent.

Checkpoints are transactional with observations and report creation. SQLite stores interrupted runs, workflows, schedules, and the execution timeline. Completion checks the run's observed evidence and the deliverable contract. The verifier records what it checked so users can inspect it.

## Roadmap

1. The initial release integrates the Windows command center, scoped execution, durable reports, native desktop observations, and local workflow scheduling.
2. Extend typed artifact generation, document formats, and read-only application adapters.
3. Add capability-specific, independently isolated adapters and deepen semantic retrieval, browser accessibility, and model evaluation.
4. Extend portability and create a signed Windows installer.

## Execution boundaries

Approved web lookups can grant access to exact result URLs. A run may read up to three of those public pages and store their text as evidence. The run does not accept arbitrary model-selected URLs.

Xpozio Calculator uses the same Dart arithmetic engine for the interactive utility and the model tool. It computes decimal results locally and attaches the expression and result as run evidence.

Microsoft Notepad uses a separate bounded worker. The worker checks the installed package, the unique draft's window title, and the editor's initial marker before sending text to that editor. It verifies the displayed draft before Xpozio saves a separate workspace copy.

Xpozio generates Paint images from bounded geometry and checks the saved bitmap bytes. A run links to its bitmap in the built-in Paint editor. The File Explorer worker can separately open the workspace output folder or select the run-generated bitmap.

Launch-only objectives can use the local Windows Applications catalog. The native worker enumerates registered entries and revalidates an exact catalog ID and display name before invoking Windows Shell open. The main task box resolves the name and opens a chooser for ambiguous results. The model has no access to the catalog or launch parameters. [Windows known folders](https://learn.microsoft.com/en-us/windows/win32/shell/knownfolderid) · [Windows Shell launch](https://learn.microsoft.com/en-us/windows/win32/shell/launch)

The Windows worker opens the operator-approved public URL or search in an installed browser. It uses the default browser unless the objective names Chrome or Edge. The agent separately collects evidence via the scoped public HTTPS transport and can render approved page snapshots in an isolated Chromium preview. The model chooses numbered same-origin links, and each navigation revalidates the destination against the last observation and the approved origin.

Web forms use a temporary context for operator sign-in and a separate context for guided browsing. Each new site continuation opens the named site for the operator and carries the task instructions and step, while the next guided context uses that site’s state. An offline form context holds writes for review. For a separate upload service, the worker checks the outgoing bytes against the selected files, resolves and pins a public IPv4 address, and sends the reviewed request once on a fresh HTTPS connection. Cookies and authentication headers from the form site stay with that site. An upload response can advance the form or generate a follow-up request, which pauses for a new approval.

Run dependencies reference existing objectives in the same workspace. The queue releases a dependent run after its prerequisites finish and orders eligible runs by stored priority and creation order. When the operator selects result handoff, the dependent run imports one snapshot per prerequisite report or answer. Scope, evidence and the handoff event are recorded in one SQLite transaction. Reopening the run reuses the imported snapshots.

The Tools page reads the gateway’s built-in tool descriptions. The gateway filters optional tools against the persisted workspace settings both when supplying actions to the worker and when invoking an action. Individual run and browser approval boundaries still apply. The execution summary groups actions, errors, recovery events, verification, and evidence from the durable ledger. The operator can copy it or save a bounded excerpt in Memory.

Repository import begins with a folder picked by the operator. It collects a bounded list of relative paths and text excerpts, skips hidden and common dependency directories, and checks that resolved entries stay inside the picked folder. The snapshot becomes a source only after the operator saves it and is available to models through the usual source scope.

A workflow save records the objective and execution scope as a revision in the same transaction as the current version. Restoring an earlier version creates a new revision. A changed workflow clears its schedule so the operator can review its new scope. Workflow input substitution affects objective text only and occurs at interactive run time. Source selection and the provider remain part of the saved workflow scope.

For desktop guidance, a separate Windows worker captures the selected window's client area and runs Windows OCR. The worker can be stopped if an app hangs during capture. The console combines OCR word boxes and accessibility controls into numbered targets. When local Ollama reports vision support, the console sends the selected-window image alongside those targets. After each approval, the console rechecks the target and native input verifies the window identity, process lifetime, foreground focus, and pointer bounds. The screenshot and proposed inputs are transient. [Windows OCR](https://learn.microsoft.com/en-us/uwp/api/windows.media.ocr.ocrengine.recognizeasync?view=winrt-26100) · [Ollama vision](https://docs.ollama.com/capabilities/vision)

The code sandbox connects only to Docker Desktop's local Linux named pipe. It verifies the official Python image identity and uses the local image ID for each new container. It supplies the approved script over stdin. Container arguments fix the filesystem, network, resource limits, and timeout. The app removes the container after each run.

Memory notes and vectors are stored in workspace SQLite. Local Ollama generates embeddings for note chunks and queries. Retrieval uses cosine similarity and keyword overlap. Explicit recall adds immutable source snapshots to the next local run. [Ollama embedding endpoint](https://docs.ollama.com/api/embed)

The coordinator can delegate planning and evidence analysis to local model calls. Specialists receive bounded source excerpts and return structured advisory notes with checked source identifiers. Their results enter the coordinator context as untrusted observations. The main runtime retains permission checks and verification. Specialist results can be reused from a completed consultation checkpoint.

The runtime's `ask_user` action transactionally stores a question and changes the run to **Waiting for you**. The queue releases its active slot while the question is open. Answering an identified pending question saves the reply and requeues the same run. The next model request receives those operator replies alongside the existing source scope and observations. Job application intake can open an operator-selected site in the existing Web forms workflow. Its separate request approvals still govern each upload and submission.
