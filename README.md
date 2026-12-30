# Xpozio

Xpozio is a Windows command center for local AI research and reporting. Start with an objective, grant access to selected source snapshots, and review the model’s actions and deliverables in a persistent timeline.

## Build and run on Windows

Install Flutter with Windows desktop support and Visual Studio with the **Desktop development with C++** workload. Browser workflows also require Node.js 20 or later and Microsoft Edge or Google Chrome. The first build resolves Dart packages and the SQLite native asset.

```powershell
flutter doctor -v
flutter pub get
npm ci --prefix browser --ignore-scripts
flutter run -d windows
```

Build the release executable from the same directory.

```powershell
flutter build windows --release
```

Open `build/windows/x64/runner/Release/xpozio.exe`. When copying the build, keep the executable, DLLs, `data` directory, browser bundle, and companion executables together.

Launch with `--workspace "C:\path\to\workspace"` to use a separate SQLite database, settings, and run history. If Flutter's Windows accessibility bridge repeatedly closes the app, launch `xpozio.exe --safe-mode` to open the workspace without exposing Flutter controls to screen readers for that session.

## Connect models

Xpozio discovers Ollama models at `http://127.0.0.1:11434`. Start Ollama and check the installed chat models with `ollama list`. Open **Settings → Models** to discover models, select one directly, or leave the Ollama model ID blank to use automatic routing. Change the default Ollama context window there or use the context settings next to an individual model. Larger windows use more memory. Hosted providers manage their context windows on the server.

The Lightweight, Balanced, and Deep profiles adjust model selection and context budgets. Ollama routing considers reported completion and tool capabilities, estimated model weight size, available memory, and recent timing. Automatic routing can switch models after repeated malformed actions. Deep also requests a separate model review against the observed source excerpts. A pinned model can fill both roles.

For an OpenAI-compatible provider, enter the API base URL including the API prefix, such as `http://127.0.0.1:1234/v1`. Discovery uses `GET /models` and decisions use `POST /chat/completions` relative to that base. Select a chat model explicitly. Remote endpoints require HTTPS and run-specific consent before they receive objectives or source material. If the provider requires bearer authentication, set `XPOZIO_API_KEY` in the app’s launch environment and enable the checkbox in provider settings. The credential stays in the environment.

Native Anthropic and Gemini adapters use their official HTTPS endpoints. Set `ANTHROPIC_API_KEY` or `GEMINI_API_KEY` in the app’s launch environment and choose a chat model in **Models**. Discovery and inference require a valid account key.

## Run an objective

1. In **Sources**, import selected UTF-8 files, add a note, or capture text from a public HTTPS page. For a redirected site, open it in the browser and copy the final URL. Capture reads direct public IPv4 HTTPS responses and extracts text without executing page scripts. **Find news** sends your search terms to Bing News and saves up to eight headlines, snippets, and publisher links from the last seven days.
2. In **Overview**, write the objective, select up to 12 sources, and choose Answer, Markdown report, or CSV table. A first objective might be “Compare the October and November inventory in my notes and create a Markdown report with citations.”
3. Select **Start run**. Xpozio chooses a supported app or browser workflow from the objective. Try “Calculate 17 times 8,” “Open Clock,” “Visit iana.org/domains and summarize it,” or “Find the latest news on BTC from the browser.” Use **Installed apps** to see the Windows catalog and **Web research** to override the web route. Ordinary answers can run with zero sources.
4. Review the result and select **Export**. Generated answers and Markdown reports can be saved as PDF, Word or Markdown. CSV tables export as CSV. Each run stores one deliverable. The **Verified** badge records a successful check of the selected deliverable and any source references against observed tool results. Deep runs also receive a model review. **Answered** marks a response without source verification. **Reuse objective** restores the text of a previous run so you can adjust the scope and submit it again.
5. Save a verified run as a workflow or create one directly. Add a field such as `{{input:topic}}` to reuse the same objective with new values. **Revision history** shows previous versions and can restore one as a new revision. Workflows with inputs run interactively. Fixed local workflows can run once or recur while Xpozio is open. Missed occurrences collapse into one run when the scheduler next dispatches.

When Xpozio needs information, the run shows **Waiting for you** and an inline reply box. Choose a suggestion or enter your own response, then select **Send reply and continue**. The question survives a restart, and the reply resumes the same run. Use **Reply and continue** to follow up on an earlier answer. The run detail and timeline show the saved answer in full.

While a report is in progress, type a direction beside the draft or in **View draft** and select **Send direction**. Xpozio applies the newest direction at the next safe step. **Write report now** finishes with the evidence gathered through that step. Use **Live session** to see page visits and excerpts as they arrive. Finished runs have an **Execution summary** that can be copied or saved as an excerpt in Memory.

Use **Refine into note** to organize a draft by topic and combine repeated findings in the background. Give optional editing instructions and continue using the workspace. When the note is ready, open it from **Runs** to review or edit the full text, export a report, or save it to Memory. Reports published from a draft retain its findings, qualifications, and source links.

In **Run options**, select **Run after** to choose prerequisite runs. Turn on **Use prerequisite results as sources** to give the dependent run the completed reports or answers once all selected prerequisites succeed. Each result uses one source slot in the dependent run. Remote workers and reviewers still require the dependent run’s data-sharing approval.

To ask about code, open **Sources → Import repository** and choose a project folder. Review the file list and save the bounded snapshot, then select it as a source for a run. Use **Import files** to add full copies of particular files when the agent needs more context.

## Desktop and web tools

- Open **Tools → Calculator** for local arithmetic. Try “Use the calculator to multiply 17 by 9” in Overview to attach the calculation as evidence in a run.
- Try “Use Notepad to write a two-sentence meeting reminder.” Xpozio opens a draft, verifies its text, and saves a `.txt` copy under your workspace’s `notepad` directory.
- Open **Tools → Paint** to draw with a brush and shapes, edit an image, or save a PNG. Try “Create a white bitmap with a blue circle in Paint” in Overview. Xpozio saves a bitmap under `windows-output` and adds an **Open in Paint** action to the run.
- For launch-only requests, Xpozio can open an app by its exact Windows catalog name. When names are shared by multiple entries, Xpozio lets you choose. In-app actions use the supported adapters.
- A web or news objective opens a live search in your Windows default browser. Name Chrome or Edge in the objective to request it. Web search collects matching results from DuckDuckGo, with Bing as a fallback. News uses Bing News. Xpozio can read up to three approved result pages. For a public URL, it opens that address and can follow up to four observed links on that origin. The browser tab stays available after the run.
- A request to find job listings and write a document routes to public research and a Markdown report when the output is automatic. Xpozio records one plan and uses previous replies to avoid asking the same search-site question again.
- **Sources → Download file** takes a direct public HTTPS URL, retrieves up to 16 MB, and opens the Windows save dialog. The download stays a file until you choose to import or open it.
- The translucent Windows activity overlay stays above the active app and lets clicks through. Use **Hide activity overlay** in the Xpozio top bar to turn it off.
- **Run after** waits for up to eight existing objectives to complete successfully. The queue holds dependent jobs across restarts. A cancelled, failed, removed, or unverified prerequisite sends the dependent job to **Needs review**.
- **Queue priority** orders ready work from High through Normal to Low, with earlier runs first within each priority. Change the priority of a queued or paused run in **Runs**. A running job keeps its place.
- **Emergency stop** pauses the running task and queued jobs and suspends scheduled dispatch. Resume schedules or individual jobs using their respective controls.
- After an inference timeout, **Continue from checkpoint** can reuse completed actions and their original permissions while the run still has actions available.
- If a publisher page denies access, the run records it and tries another approved result or continues with the sources already read. The timeline shows **Recovery review** when Xpozio changes course. If it cannot finish a Markdown report after recovery attempts, it can save the available evidence as a partial report.

### Reviewer settings

Open **Reviewer settings**, enable the reviewer, select its provider and chat model, then save. The reviewer can use a different model from the worker. It examines recorded steps, explains what to change after failures, and accepts or returns answers and reports for revision. In an approved web search it can request another read or a focused search within the original topic. For a job report it can ask for direct posting links, stronger coverage, and removal of duplicates. Run history displays the reviewer feedback and any recommendations the worker followed.

Saving applies the reviewer to new runs and existing runs that can continue. The live run uses the new reviewer for its next review. If the new reviewer uses a different remote endpoint, approve sharing for the existing run before the change applies.

The default supervised time limit is 30 minutes and the default is three draft revisions. **Reviewer settings** lets you change both, and **Permissions** offers action budgets up to 64. Reviewer calls have their own timeout. A run can continue when its reviewer becomes unavailable, and the timeline records the missed reviews. Work remains visible if the revision limit is reached. Saved workflows retain the reviewer captured with them.

On an existing paused, failed, or **Needs review** run, choose **Add reviewer and continue** or **Change reviewer and continue**. Pick the reviewer for that run and add actions if it used its budget. The reviewer gets the stop reason, completed steps, prior replies, evidence, and saved draft. It can recommend a different approach within the run’s existing permissions. If an ordinary clarification is pending, it can continue without the question when the answer is unnecessary. It preserves questions that require your input and application approval prompts. If the selected reviewer is unavailable, a recovered report stays a draft until it can be reviewed.

Interactive runs ask before sharing excerpts or drafts with a remote reviewer. Scheduled workflows use local providers. The reviewer can guide public application discovery. Signed-in form contents, uploads, submissions, and their approvals remain in Web forms.

## Signed-in web forms

For a job application objective, include the role or a direct HTTPS posting link. If Xpozio searches first, choose a listing to check. Xpozio checks the landing page and opens a visible application browser for the selected posting. It inspects the application fields when available or shows when the site requires sign-in. Review each upload and submission separately. After checking the site's confirmation, you can record completion in the original run.

**Web settings** accepts optional SearXNG and Crawl4AI service URLs. Use the base URL, including a path prefix if applicable. Loopback HTTP and remote HTTPS are supported. Enable JSON output in SearXNG, then select **Test SearXNG** or **Test Crawl4AI** and save. Set `XPOZIO_SEARXNG_TOKEN` or `XPOZIO_CRAWL4AI_TOKEN` before launching Xpozio if your service requires bearer authentication. The built-in public search and page reader remain available when the settings are blank or a service is unreachable. Signed-in browsing and form controls stay in the application browser. [SearXNG search API](https://docs.searxng.org/dev/search_api.html) · [Crawl4AI self-hosting](https://docs.crawl4ai.com/core/self-hosting/)

1. Start a form task from the main box with the site address to open the sign-in browser automatically. Sign in yourself, then select **Continue task after sign-in**. **Show browser** brings the active window forward.
2. Tell Xpozio which form to find and what to enter. **Find form with AI** lets the local model follow up to six visible links on that site and draft the fields. You can also open the form yourself and choose **Inspect open form**.
3. Check or edit the draft. For an attachment field, use **Choose file** or **Choose files** to select the files yourself. Xpozio can draft later steps using the same instructions.
4. Select **Review or continue** on a step or **Review submission** on the final form. The review shows the method, destination, values, and any file names and sizes. Its confirmation authorizes exactly that request. A separate upload service and a later form submission each get their own review.
5. When Xpozio offers a continuation on another site, select **Open next site** and sign in there if required. Return to Xpozio and choose **Find form with AI** to continue with the same instructions. **Open another site** also accepts a site address you supply.

The workflow handles up to eight steps across approved HTTPS sites. Select up to three files, with a limit of 4 MB per file and 8 MB total for the active site’s form. Supported external uploads send matching selected bytes to a public HTTPS endpoint using a signed upload URL or supported upload fields when supplied. Xpozio uses a fresh connection for that service, keeps site cookies in the browser, and does not retry a write when its outcome is uncertain. Simultaneous writes and transformed attachments are outside the workflow. Leaving **Web forms** closes the session.

Browser startup, page loading, file preparation, and network writes have separate deadlines. Local Ollama replies stream with separate first-response and inactivity limits, plus an overall limit.

## Desktop guide

Open a Windows app and choose its window in **Desktop guide**. An objective such as “In the selected window, click Advanced view” also opens the guide from the main task box. **Capture and read text** combines Windows accessibility labels with OCR. **Watch window** refreshes the selected preview. **Propose an action** adds an image when a local Ollama vision model is available. Screenshots stay in memory.

Read the proposed action and its marked target, then choose **Approve this input** or **Decline**. The guide checks the window and target again, performs one approved input, and observes the result before proposing another. The guide supports clicks, double-clicks, scrolling, plain text entry, and navigation keys. Windows password controls and protected windows can block input. Use **Web forms** for signed-in browser workflows and approvals.

## Code sandbox

Start Docker Desktop's Linux engine and preload the official Python image once. In **Code sandbox**, paste a Python script or ask local Ollama to draft one. Review the source and select **Approve and run**. The editor displays stdout, stderr, and the exit code. You can add successful output to Sources.

```powershell
docker pull docker.io/library/python:3.13-alpine
```

Each run uses a local Linux container with no external network, a read-only root, no host mounts, and a writable temporary directory. Xpozio bounds runtime, memory, processes, and output. [Docker container options](https://docs.docker.com/reference/cli/docker/container/run/) · [Docker network isolation](https://docs.docker.com/engine/network/drivers/none/)

## Memory and agent teams

Use **Memory** to create, edit, search, and delete notes. Notes record their origin. Install the local embedding model to enable semantic search. The app can still match keywords when the model is unavailable. **Search memory** in the task box adds up to three matching notes as source snapshots for a local run. Edits to a note leave existing copies in Sources intact.

```powershell
ollama pull all-minilm:22m
```

**Agent team** assigns a local planner and evidence analyst before the main run. They read bounded excerpts from the selected sources and return advice to the coordinator. Tasks can use two simultaneous consultations when enough memory is available. The timeline shows the individual model runs. The primary agent still has to read and cite the source evidence.

## Permissions and data

- **Tools** lists built-in model actions, their inputs, permissions and effects. Optional model actions can be turned off for the workspace. **Permissions** sets the action budget and report-writing default for new runs. The objective and permission scope are saved with each run.
- **Desktop view** provides operator-initiated monitor snapshots, window discovery and focus, and direct-child Windows UI Automation descriptions. Monitor previews stay in memory. **Save control labels** previews a text observation before saving it to Sources.
- The workspace lives under `%LOCALAPPDATA%\Xpozio`. SQLite stores source snapshots, settings, workflows, checkpoints, and run history. Reports can contain excerpts from a source after its snapshot is removed.
- Common credential patterns are redacted before persistence. Review source text before importing it, particularly for runs that use a remote provider.
- To extend the tool registry, define a typed action and permission contract in `lib/src/core/tools.dart` and expose its argument shape in `lib/src/core/runtime.dart`. Handlers return structured observations and operate within the run scope.

## Development

| Path | Contents |
| --- | --- |
| `lib/main.dart` | Flutter entry point |
| `lib/src/core/` | Workflows, persistence, providers, and tool integrations |
| `lib/src/ui/` | App shell, shared widgets, and screens in `pages/` |
| `browser/` | Node.js helpers for browser research and signed-in forms |
| `windows/runner/` | Windows application runner and companion tools |
| `test/` | Dart and Flutter tests |
| `docs/` | Architecture and implementation notes |

Run the checks from the repository root after installing the dependencies.

```powershell
flutter analyze
flutter test
node --test browser/render.test.cjs
```

See the [architecture and roadmap](docs/architecture.md) and [implementation status](docs/implementation-status.md).

- [Ollama structured output documentation](https://docs.ollama.com/capabilities/structured-outputs)
- [Chat Completions API reference](https://developers.openai.com/api/reference/resources/chat)
- [Flutter Windows platform channels](https://docs.flutter.dev/platform-integration/platform-channels)
- [SQLite for Dart](https://pub.dev/packages/sqlite3)
- [Windows UI Automation clients](https://learn.microsoft.com/en-us/windows/win32/winauto/uiauto-clientsoverview)
- [Bing News search](https://www.microsoft.com/en-us/bing/features/bing-news/)
- [Anthropic Messages API](https://platform.claude.com/docs/en/api/messages)
- [Gemini Generate Content API](https://aistudio.google.com/api-reference/generate-content)
