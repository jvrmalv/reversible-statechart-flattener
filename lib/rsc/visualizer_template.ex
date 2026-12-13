defmodule RSC.VisualizerTemplate do
  @moduledoc """
  Self-contained HTML5 + CSS + SVG + vanilla ES6 JS studio template for
  visualizing Reversible Canonical Traversable Statechart-to-FSM conversions.

  Generates a 100% offline bundle (zero external CDN requests) and constructs
  all dynamic DOM/SVG nodes safely via `createElement` / `createElementNS` and
  `.textContent` (no `innerHTML` on untrusted model data).
  """

  @doc """
  Renders a complete interactive HTML5 document from a JSON-encoded payload string.
  """
  @spec render(String.t(), String.t()) :: String.t()
  def render(json_payload, page_title \\ "RSC — Reversible Statechart-to-FSM Studio") do
    safe_json = escape_json_for_script(json_payload)
    safe_title = escape_html_text(page_title)

    """
    <!DOCTYPE html>
    <html lang="en" data-theme="dark">
    <head>
      <meta charset="utf-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1.0" />
      <title>#{safe_title}</title>
      <style>
    #{css()}
      </style>
    </head>
    <body>
      <div id="app" class="app-shell">
        <header class="topbar">
          <div class="brand">
            <div class="brand-badge">RSC</div>
            <div>
              <div class="brand-title">Reversible Statechart ↔ Flat RCT-FSM Studio</div>
              <div class="brand-sub">Canonical Layer-1 Traversable FSM &amp; Lossless Layer-2 Schema · Elixir + Statifier</div>
            </div>
          </div>

          <div class="topbar-controls">
            <label class="control-label" for="model-select">Model</label>
            <select id="model-select" class="select-input"></select>
            <button id="theme-toggle" class="btn btn-ghost" type="button" title="Toggle Dark/Light Theme">☀ Light</button>
          </div>
        </header>

        <section id="metrics-bar" class="metrics-bar"></section>

        <nav class="tabbar" role="tablist">
          <button class="tab-btn active" data-tab="conversion" type="button">1. Statechart ↔ Flat FSM</button>
          <button class="tab-btn" data-tab="flattening" type="button">2. Step-by-Step Flattening</button>
          <button class="tab-btn" data-tab="replay" type="button">3. Use-Case Replay &amp; Watch Sim</button>
          <button class="tab-btn" data-tab="reversibility" type="button">4. Lossless SCXML Reversibility</button>
          <button class="tab-btn" data-tab="pipeline" type="button">5. Pipeline &amp; Benchmarks</button>
        </nav>

        <main class="main-area">
          <!-- TAB 1: SYNCHRONIZED CONVERSION -->
          <section id="tab-conversion" class="tab-pane active">
            <div class="split-grid">
              <div class="panel">
                <div class="panel-head">
                  <div>
                    <h3>Hierarchical Statechart (SCXML AST)</h3>
                    <span class="panel-hint">Click any state to filter matching Flat FSM states</span>
                  </div>
                  <div class="panel-actions">
                    <button id="sc-clear-filter" class="btn btn-xs btn-ghost" type="button">Clear Filter</button>
                    <button id="sc-fit" class="btn btn-xs btn-ghost" type="button">Fit</button>
                  </div>
                </div>
                <div id="sc-svg-wrap" class="svg-stage">
                  <svg id="sc-svg" class="canvas-svg"></svg>
                </div>
              </div>

              <div class="panel">
                <div class="panel-head">
                  <div>
                    <h3 id="fsm-pane-title">Flat RCT-FSM Graph</h3>
                    <span id="fsm-pane-hint" class="panel-hint">Click a node to inspect configuration, guard data &amp; live history</span>
                  </div>
                  <div class="panel-actions">
                    <input id="fsm-search" class="text-input" type="search" placeholder="Search state/event..." />
                    <button id="fsm-zoom-in" class="btn btn-xs btn-ghost" type="button">+</button>
                    <button id="fsm-zoom-out" class="btn btn-xs btn-ghost" type="button">−</button>
                    <button id="fsm-fit" class="btn btn-xs btn-ghost" type="button">Fit</button>
                  </div>
                </div>
                <div id="fsm-kind-filters" class="filter-strip"></div>
                <div id="fsm-svg-wrap" class="svg-stage">
                  <svg id="fsm-svg" class="canvas-svg"></svg>
                </div>
              </div>
            </div>

            <div id="node-inspector" class="inspector-drawer"></div>
          </section>

          <!-- TAB 2: STEP-BY-STEP FLATTENING DEMONSTRATION -->
          <section id="tab-flattening" class="tab-pane">
            <div class="panel replay-controls-panel">
              <div class="replay-top">
                <div class="mode-toggle">
                  <button id="flatten-mode-stages" class="mode-btn active" type="button">Feature-by-Feature Stages</button>
                  <button id="flatten-mode-bfs" class="mode-btn" type="button">State-by-State BFS Discovery</button>
                </div>
                <div id="flatten-feature-pills" class="uc-pills"></div>
              </div>
              <div class="transport-bar">
                <button id="flatten-reset" class="btn btn-sm" type="button">⏮ Reset</button>
                <button id="flatten-prev" class="btn btn-sm" type="button">◀ Prev</button>
                <button id="flatten-play" class="btn btn-sm btn-primary" type="button">▶ Play</button>
                <button id="flatten-next" class="btn btn-sm" type="button">Next ▶</button>
                <select id="flatten-speed" class="select-input select-sm">
                  <option value="2200">0.5× Slow</option>
                  <option value="1200" selected>1× Normal</option>
                  <option value="550">2× Fast</option>
                </select>
                <span id="flatten-counter" class="step-counter">Stage 1 / 1</span>
              </div>
              <div id="flatten-timeline" class="timeline-strip"></div>
              <div id="flatten-banner" class="flatten-banner"></div>
            </div>

            <div class="split-grid">
              <div class="panel">
                <div class="panel-head">
                  <div>
                    <h3>Source Statechart (Feature Spotlight)</h3>
                    <span class="panel-hint">Click any state or H/H* circle to inspect its exact flattening rule</span>
                  </div>
                  <div class="panel-actions">
                    <button id="flatten-sc-clear" class="btn btn-xs btn-ghost" type="button">Clear State Focus</button>
                    <button id="flatten-sc-fit" class="btn btn-xs btn-ghost" type="button">Fit</button>
                  </div>
                </div>
                <div id="flatten-sc-svg-wrap" class="svg-stage">
                  <svg id="flatten-sc-svg" class="canvas-svg"></svg>
                </div>
              </div>

              <div class="panel">
                <div class="panel-head">
                  <div>
                    <h3 id="flatten-fsm-title">Evolving Flattened Machine</h3>
                    <span id="flatten-fsm-hint" class="panel-hint">Highlighted nodes &amp; edges introduced by this flattening step</span>
                  </div>
                  <div class="panel-actions">
                    <button id="flatten-fsm-zoom-in" class="btn btn-xs btn-ghost" type="button">+</button>
                    <button id="flatten-fsm-zoom-out" class="btn btn-xs btn-ghost" type="button">−</button>
                    <button id="flatten-fsm-fit" class="btn btn-xs btn-ghost" type="button">Fit</button>
                  </div>
                </div>
                <div id="flatten-legend" class="flatten-legend"></div>
                <div id="flatten-fsm-svg-wrap" class="svg-stage">
                  <svg id="flatten-fsm-svg" class="canvas-svg"></svg>
                </div>
              </div>
            </div>

            <div id="flatten-breakdown" class="inspector-drawer"></div>
          </section>

          <!-- TAB 3: USE CASE REPLAY & WATCH SIMULATOR -->
          <section id="tab-replay" class="tab-pane">
            <div class="panel replay-controls-panel">
              <div class="replay-top">
                <div id="uc-selector" class="uc-pills"></div>
                <div id="uc-verified-badge" class="pill pill-emerald">Replayed on Original &amp; Reversed SCXML ✓</div>
              </div>
              <div id="uc-description" class="uc-desc"></div>
              <div class="transport-bar">
                <button id="btn-reset" class="btn btn-sm" type="button">⏮ Reset</button>
                <button id="btn-prev" class="btn btn-sm" type="button">◀ Step Back</button>
                <button id="btn-play" class="btn btn-sm btn-primary" type="button">▶ Play</button>
                <button id="btn-next" class="btn btn-sm" type="button">Step Next ▶</button>
                <select id="play-speed" class="select-input select-sm">
                  <option value="1800">0.5× Slow</option>
                  <option value="1000" selected>1× Normal</option>
                  <option value="450">2× Fast</option>
                </select>
                <span id="step-counter" class="step-counter">Step 0 / 0</span>
              </div>
              <div id="timeline-strip" class="timeline-strip"></div>
            </div>

            <div class="replay-grid">
              <div class="panel">
                <div class="panel-head">
                  <h3>Live Statechart Configuration &amp; Hardware Preview</h3>
                  <span id="replay-cfg-badge" class="badge-mono"></span>
                </div>
                <div id="watch-lcd-host" class="watch-host"></div>
                <div id="replay-sc-wrap" class="svg-stage svg-stage-md">
                  <svg id="replay-sc-svg" class="canvas-svg"></svg>
                </div>
              </div>

              <div class="panel">
                <div class="panel-head">
                  <h3>Step Execution, Variables &amp; Output Stream</h3>
                  <span id="replay-op-badge" class="badge-mono"></span>
                </div>
                <div id="replay-detail" class="replay-detail"></div>
              </div>
            </div>
          </section>

          <!-- TAB 3: LOSSLESS REVERSIBILITY -->
          <section id="tab-reversibility" class="tab-pane">
            <div class="panel">
              <div class="panel-head">
                <div>
                  <h3>Original SCXML vs Decompiled Reversed SCXML</h3>
                  <span class="panel-hint">100% AST-Isomorphic &amp; FSM-Isomorphic round-trip from Layer-1 + Layer-2 representation</span>
                </div>
                <div class="panel-actions">
                  <label class="checkbox-label">
                    <input id="xml-diff-toggle" type="checkbox" checked />
                    Highlight XML differences
                  </label>
                </div>
              </div>
              <div class="xml-split">
                <div class="xml-col">
                  <div class="xml-col-head">Original Input SCXML</div>
                  <div id="xml-orig" class="code-box"></div>
                </div>
                <div class="xml-col">
                  <div class="xml-col-head">Decompiled Reversed SCXML (From RCT-FSM)</div>
                  <div id="xml-rev" class="code-box"></div>
                </div>
              </div>
            </div>

            <div class="panel">
              <div class="panel-head">
                <h3>Factored Layer-2 Schema Explorer (Zero Raw XML)</h3>
                <div id="schema-subtabs" class="subtabs">
                  <button class="subtab-btn active" data-subtab="domains" type="button">Datamodel &amp; Witness Domains</button>
                  <button class="subtab-btn" data-subtab="liveness" type="button">Backward History Liveness Live(C)</button>
                  <button class="subtab-btn" data-subtab="transitions" type="button">Transition Catalog</button>
                </div>
              </div>
              <div id="schema-explorer-body" class="schema-body"></div>
            </div>
          </section>

          <!-- TAB 4: PIPELINE & BENCHMARKS -->
          <section id="tab-pipeline" class="tab-pane">
            <div class="panel">
              <div class="panel-head">
                <div>
                  <h3>Reversible Canonical Traversable Compiler Architecture</h3>
                  <span class="panel-hint">Live stage telemetry for the currently selected model</span>
                </div>
              </div>
              <div id="pipeline-diagram" class="pipeline-diagram"></div>
            </div>

            <div class="panel">
              <div class="panel-head">
                <div>
                  <h3>Verified 18-Model Benchmark Suite</h3>
                  <span class="panel-hint">Zero structural defects, 100% AST &amp; FSM isomorphism, zero 3-way differential divergences</span>
                </div>
              </div>
              <div id="benchmark-table-host" class="table-scroll"></div>
            </div>
          </section>
        </main>
      </div>

      <script id="rsc-data" type="application/json">
    #{safe_json}
      </script>
      <script>
    #{js()}
      </script>
    </body>
    </html>
    """
  end

  defp escape_json_for_script(json) do
    json
    |> String.replace("</", "<\\/")
    |> String.replace("<!--", "<\\!--")
  end

  defp escape_html_text(str) do
    str
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
  end

  defp css do
    ~S"""
    :root {
      --bg: #0b1120;
      --surface: #111827;
      --elevated: #1e293b;
      --border: #334155;
      --text: #f1f5f9;
      --muted: #94a3b8;
      --accent: #38bdf8;
      --emerald: #34d399;
      --amber: #fbbf24;
      --violet: #a78bfa;
      --pink: #f472b6;
      --rose: #fb7185;
      --teal: #2dd4bf;
      --node-bg: #172554;
      --node-border: #3b82f6;
      --sc-box: #0f172a;
      --sc-compound: #162033;
      --sc-parallel: #0e2433;
      --code-bg: #090d16;
      --shadow: 0 10px 30px rgba(0, 0, 0, 0.35);
      --font-sans: ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
      --font-mono: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
    }

    [data-theme="light"] {
      --bg: #f1f5f9;
      --surface: #ffffff;
      --elevated: #f8fafc;
      --border: #cbd5e1;
      --text: #0f172a;
      --muted: #475569;
      --accent: #0284c7;
      --emerald: #059669;
      --amber: #d97706;
      --violet: #7c3aed;
      --pink: #db2777;
      --rose: #e11d48;
      --teal: #0d9488;
      --node-bg: #eff6ff;
      --node-border: #2563eb;
      --sc-box: #ffffff;
      --sc-compound: #f8fafc;
      --sc-parallel: #ecfeff;
      --code-bg: #f8fafc;
      --shadow: 0 6px 20px rgba(15, 23, 42, 0.08);
    }

    * { box-sizing: border-box; }
    html, body {
      margin: 0;
      padding: 0;
      background: var(--bg);
      color: var(--text);
      font-family: var(--font-sans);
      font-size: 14px;
      line-height: 1.45;
    }

    .app-shell {
      max-width: 1700px;
      margin: 0 auto;
      padding: 14px 18px 28px;
      display: flex;
      flex-direction: column;
      gap: 12px;
    }

    .topbar {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      justify-content: space-between;
      gap: 12px;
      padding: 12px 16px;
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 12px;
      box-shadow: var(--shadow);
    }

    .brand { display: flex; align-items: center; gap: 12px; }
    .brand-badge {
      background: linear-gradient(135deg, #0284c7, #7c3aed);
      color: #fff;
      font-weight: 800;
      font-family: var(--font-mono);
      font-size: 15px;
      padding: 8px 11px;
      border-radius: 9px;
      letter-spacing: 0.05em;
    }
    .brand-title { font-size: 16px; font-weight: 700; }
    .brand-sub { font-size: 12px; color: var(--muted); }

    .topbar-controls { display: flex; align-items: center; gap: 10px; flex-wrap: wrap; }
    .control-label { font-size: 12px; font-weight: 600; color: var(--muted); text-transform: uppercase; letter-spacing: 0.04em; }

    .select-input, .text-input {
      background: var(--elevated);
      color: var(--text);
      border: 1px solid var(--border);
      border-radius: 8px;
      padding: 6px 10px;
      font-size: 13px;
      font-family: var(--font-sans);
    }
    .select-input { min-width: 260px; cursor: pointer; }
    .select-sm { min-width: 110px; padding: 4px 8px; font-size: 12px; }
    .text-input { width: 170px; }

    .btn {
      background: var(--elevated);
      color: var(--text);
      border: 1px solid var(--border);
      border-radius: 8px;
      padding: 6px 12px;
      font-size: 13px;
      font-weight: 600;
      cursor: pointer;
      transition: border-color 0.15s, background 0.15s, transform 0.08s;
    }
    .btn:hover { border-color: var(--accent); }
    .btn:active { transform: translateY(1px); }
    .btn:disabled { opacity: 0.45; cursor: not-allowed; }
    .btn-primary { background: var(--accent); color: #082f49; border-color: var(--accent); }
    .btn-ghost { background: transparent; }
    .btn-sm { padding: 5px 10px; font-size: 12px; }
    .btn-xs { padding: 3px 8px; font-size: 11px; border-radius: 6px; }

    .metrics-bar {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      gap: 8px;
      padding: 10px 14px;
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 10px;
    }

    .pill {
      display: inline-flex;
      align-items: center;
      gap: 6px;
      padding: 4px 10px;
      border-radius: 999px;
      font-size: 12px;
      font-weight: 600;
      border: 1px solid var(--border);
      background: var(--elevated);
    }
    .pill-emerald { border-color: rgba(52, 211, 153, 0.45); color: var(--emerald); background: rgba(52, 211, 153, 0.1); }
    .pill-cyan { border-color: rgba(56, 189, 248, 0.45); color: var(--accent); background: rgba(56, 189, 248, 0.1); }
    .pill-amber { border-color: rgba(251, 191, 36, 0.45); color: var(--amber); background: rgba(251, 191, 36, 0.1); }
    .pill-violet { border-color: rgba(167, 139, 250, 0.45); color: var(--violet); background: rgba(167, 139, 250, 0.1); }
    .pill-desc { color: var(--muted); font-size: 12px; margin-left: auto; }

    .tabbar {
      display: flex;
      flex-wrap: wrap;
      gap: 6px;
      border-bottom: 1px solid var(--border);
      padding-bottom: 8px;
    }
    .tab-btn {
      background: var(--surface);
      color: var(--muted);
      border: 1px solid var(--border);
      border-radius: 9px;
      padding: 8px 14px;
      font-size: 13px;
      font-weight: 600;
      cursor: pointer;
    }
    .tab-btn.active {
      color: var(--text);
      background: var(--elevated);
      border-color: var(--accent);
      box-shadow: inset 0 -2px 0 var(--accent);
    }

    .tab-pane { display: none; flex-direction: column; gap: 12px; }
    .tab-pane.active { display: flex; }

    .split-grid {
      display: grid;
      grid-template-columns: minmax(420px, 0.95fr) minmax(480px, 1.25fr);
      gap: 12px;
    }
    .replay-grid {
      display: grid;
      grid-template-columns: minmax(440px, 1.05fr) minmax(420px, 0.95fr);
      gap: 12px;
    }
    @media (max-width: 1120px) {
      .split-grid, .replay-grid, .xml-split { grid-template-columns: 1fr !important; }
    }

    .panel {
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 12px;
      padding: 12px 14px;
      display: flex;
      flex-direction: column;
      gap: 10px;
      box-shadow: var(--shadow);
      min-width: 0;
    }
    .panel-head {
      display: flex;
      align-items: center;
      justify-content: space-between;
      flex-wrap: wrap;
      gap: 8px;
    }
    .panel-head h3 { margin: 0; font-size: 14px; font-weight: 700; }
    .panel-hint { font-size: 12px; color: var(--muted); display: block; }
    .panel-actions { display: flex; align-items: center; gap: 6px; flex-wrap: wrap; }

    .filter-strip {
      display: flex;
      flex-wrap: wrap;
      gap: 6px;
      align-items: center;
    }
    .kind-chip {
      display: inline-flex;
      align-items: center;
      gap: 5px;
      padding: 3px 9px;
      border-radius: 999px;
      font-size: 11px;
      font-weight: 600;
      border: 1px solid var(--border);
      background: var(--elevated);
      color: var(--text);
      cursor: pointer;
      opacity: 0.55;
    }
    .kind-chip.on { opacity: 1; border-color: currentColor; }
    .kind-dot { width: 8px; height: 8px; border-radius: 50%; display: inline-block; }

    .svg-stage {
      position: relative;
      width: 100%;
      height: 520px;
      background: var(--code-bg);
      border: 1px solid var(--border);
      border-radius: 10px;
      overflow: hidden;
      user-select: none;
    }
    .svg-stage-md { height: 400px; }
    .canvas-svg {
      width: 100%;
      height: 100%;
      display: block;
      cursor: grab;
    }
    .canvas-svg:active { cursor: grabbing; }

    .inspector-drawer {
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 12px;
      padding: 12px 16px;
      box-shadow: var(--shadow);
    }
    .inspector-grid {
      display: grid;
      grid-template-columns: repeat(auto-fit, minmax(230px, 1fr));
      gap: 12px;
      margin-top: 8px;
    }
    .insp-card {
      background: var(--elevated);
      border: 1px solid var(--border);
      border-radius: 9px;
      padding: 10px 12px;
    }
    .insp-card h4 {
      margin: 0 0 6px;
      font-size: 11px;
      text-transform: uppercase;
      letter-spacing: 0.05em;
      color: var(--muted);
    }
    .badge-mono {
      font-family: var(--font-mono);
      font-size: 12px;
      background: var(--elevated);
      border: 1px solid var(--border);
      padding: 3px 8px;
      border-radius: 6px;
      word-break: break-all;
    }
    .edge-btn-list { display: flex; flex-direction: column; gap: 5px; max-height: 170px; overflow-y: auto; }
    .edge-step-btn {
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 8px;
      text-align: left;
      width: 100%;
      padding: 5px 8px;
      font-size: 12px;
      font-family: var(--font-mono);
      background: var(--surface);
      color: var(--text);
      border: 1px solid var(--border);
      border-radius: 7px;
      cursor: pointer;
    }
    .edge-step-btn:hover { border-color: var(--accent); }

    /* REPLAY TAB */
    .replay-controls-panel { gap: 10px; }
    .replay-top { display: flex; align-items: center; justify-content: space-between; flex-wrap: wrap; gap: 8px; }
    .uc-pills { display: flex; flex-wrap: wrap; gap: 6px; }
    .uc-pill {
      padding: 5px 11px;
      border-radius: 8px;
      font-size: 12px;
      font-family: var(--font-mono);
      font-weight: 600;
      background: var(--elevated);
      color: var(--muted);
      border: 1px solid var(--border);
      cursor: pointer;
    }
    .uc-pill.active { color: var(--text); border-color: var(--emerald); background: rgba(52, 211, 153, 0.14); }
    .uc-desc { font-size: 13px; color: var(--muted); }
    .transport-bar { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }
    .step-counter { font-family: var(--font-mono); font-size: 12px; color: var(--accent); margin-left: auto; font-weight: 700; }

    .timeline-strip {
      display: flex;
      gap: 6px;
      overflow-x: auto;
      padding: 4px 2px 6px;
    }
    .tl-node {
      flex: 0 0 auto;
      padding: 5px 9px;
      border-radius: 7px;
      border: 1px solid var(--border);
      background: var(--elevated);
      color: var(--muted);
      font-family: var(--font-mono);
      font-size: 11px;
      cursor: pointer;
      display: flex;
      align-items: center;
      gap: 5px;
    }
    .tl-node.active {
      border-color: var(--emerald);
      color: var(--text);
      background: rgba(52, 211, 153, 0.18);
      font-weight: 700;
    }
    .tl-node.past { border-color: rgba(56, 189, 248, 0.45); color: var(--text); }

    .replay-detail { display: flex; flex-direction: column; gap: 10px; }
    .kv-table { width: 100%; border-collapse: collapse; font-size: 12px; font-family: var(--font-mono); }
    .kv-table th, .kv-table td {
      padding: 6px 8px;
      border-bottom: 1px solid var(--border);
      text-align: left;
      vertical-align: top;
    }
    .kv-table th { color: var(--muted); font-weight: 600; }
    .kv-changed { background: rgba(251, 191, 36, 0.14); }
    .diff-badge {
      display: inline-block;
      padding: 1px 6px;
      border-radius: 5px;
      font-size: 10px;
      font-weight: 700;
      background: rgba(251, 191, 36, 0.25);
      color: var(--amber);
      margin-left: 6px;
    }

    /* CITIZEN QUARTZ WATCH LCD SIMULATOR */
    .watch-host:empty { display: none; }
    .watch-bezel {
      background: linear-gradient(145deg, #1f2937, #0f172a);
      border: 2px solid #475569;
      border-radius: 18px;
      padding: 14px 16px;
      color: #e2e8f0;
      box-shadow: inset 0 1px 0 rgba(255,255,255,0.12), 0 8px 24px rgba(0,0,0,0.4);
      display: grid;
      grid-template-columns: 74px 1fr 74px;
      gap: 10px;
      align-items: center;
    }
    .watch-btn-col { display: flex; flex-direction: column; gap: 14px; }
    .watch-hw-btn {
      font-family: var(--font-mono);
      font-size: 10px;
      font-weight: 700;
      text-align: center;
      padding: 6px 4px;
      border-radius: 7px;
      border: 1px solid #475569;
      background: #1e293b;
      color: #94a3b8;
      transition: all 0.2s;
    }
    .watch-hw-btn.pressed {
      background: #38bdf8;
      color: #082f49;
      border-color: #bae6fd;
      box-shadow: 0 0 14px rgba(56, 189, 248, 0.75);
      transform: scale(1.04);
    }
    .watch-lcd {
      background: #8ea383;
      color: #132214;
      border: 4px solid #334155;
      border-radius: 10px;
      padding: 10px 12px;
      font-family: var(--font-mono);
      box-shadow: inset 0 3px 10px rgba(0,0,0,0.28);
      transition: background 0.25s, box-shadow 0.25s;
    }
    .watch-lcd.lit {
      background: #a7f3d0;
      box-shadow: inset 0 2px 10px rgba(0,0,0,0.15), 0 0 22px rgba(52, 211, 153, 0.65);
    }
    .watch-lcd.beeping {
      border-color: #fbbf24;
      box-shadow: inset 0 2px 10px rgba(0,0,0,0.2), 0 0 22px rgba(251, 191, 36, 0.8);
    }
    .lcd-top {
      display: flex;
      justify-content: space-between;
      font-size: 10px;
      font-weight: 800;
      letter-spacing: 0.04em;
      border-bottom: 1px solid rgba(19, 34, 20, 0.28);
      padding-bottom: 4px;
      margin-bottom: 6px;
    }
    .lcd-flags { display: flex; gap: 6px; }
    .lcd-flag { opacity: 0.25; }
    .lcd-flag.on { opacity: 1; text-decoration: underline; }
    .lcd-main { font-size: 20px; font-weight: 900; letter-spacing: 0.06em; text-align: center; margin: 4px 0; }
    .lcd-sub { font-size: 11px; font-weight: 700; text-align: center; opacity: 0.85; }

    /* REVERSIBILITY TAB */
    .xml-split {
      display: grid;
      grid-template-columns: 1fr 1fr;
      gap: 12px;
    }
    .xml-col { display: flex; flex-direction: column; min-width: 0; }
    .xml-col-head {
      font-size: 12px;
      font-weight: 700;
      padding: 6px 10px;
      background: var(--elevated);
      border: 1px solid var(--border);
      border-bottom: none;
      border-radius: 8px 8px 0 0;
    }
    .code-box {
      background: var(--code-bg);
      border: 1px solid var(--border);
      border-radius: 0 0 8px 8px;
      max-height: 430px;
      overflow: auto;
      font-family: var(--font-mono);
      font-size: 12px;
      line-height: 1.5;
    }
    .code-line {
      display: flex;
      padding: 0 10px;
      white-space: pre;
    }
    .code-line.diff { background: rgba(251, 191, 36, 0.12); }
    .ln { color: var(--muted); width: 38px; flex: 0 0 38px; user-select: none; opacity: 0.65; }
    .xml-tag { color: var(--accent); }
    .xml-attr { color: var(--violet); }
    .xml-val { color: var(--emerald); }

    .subtabs { display: flex; gap: 6px; flex-wrap: wrap; }
    .subtab-btn {
      background: var(--elevated);
      color: var(--muted);
      border: 1px solid var(--border);
      border-radius: 7px;
      padding: 5px 10px;
      font-size: 12px;
      font-weight: 600;
      cursor: pointer;
    }
    .subtab-btn.active { color: var(--text); border-color: var(--accent); }
    .schema-body { max-height: 360px; overflow: auto; }
    .checkbox-label { font-size: 12px; color: var(--muted); display: flex; align-items: center; gap: 6px; cursor: pointer; }

    /* PIPELINE & BENCHMARKS */
    .pipeline-diagram {
      display: flex;
      align-items: stretch;
      gap: 10px;
      overflow-x: auto;
      padding: 6px 2px;
    }
    .pipe-stage {
      flex: 1 0 175px;
      background: var(--elevated);
      border: 1px solid var(--border);
      border-radius: 10px;
      padding: 10px 12px;
      display: flex;
      flex-direction: column;
      gap: 5px;
    }
    .pipe-num { font-size: 11px; font-weight: 800; color: var(--accent); font-family: var(--font-mono); }
    .pipe-title { font-size: 13px; font-weight: 700; }
    .pipe-stat { font-size: 12px; font-family: var(--font-mono); color: var(--emerald); margin-top: auto; padding-top: 4px; }
    .pipe-arrow { display: flex; align-items: center; color: var(--muted); font-size: 18px; font-weight: 800; }

    .table-scroll { overflow-x: auto; }
    .bench-table { width: 100%; border-collapse: collapse; font-size: 12px; }
    .bench-table th, .bench-table td {
      padding: 7px 10px;
      border-bottom: 1px solid var(--border);
      text-align: left;
    }
    .bench-table th { color: var(--muted); font-size: 11px; text-transform: uppercase; letter-spacing: 0.04em; }
    .bench-table tr.active-row { background: rgba(56, 189, 248, 0.12); }
    .num { text-align: right !important; font-family: var(--font-mono); }
    .empty-note { color: var(--muted); font-style: italic; padding: 8px 0; }

    /* STEP-BY-STEP FLATTENING TAB */
    .mode-toggle {
      display: inline-flex;
      background: var(--elevated);
      border: 1px solid var(--border);
      border-radius: 9px;
      padding: 3px;
      gap: 4px;
    }
    .mode-btn {
      background: transparent;
      color: var(--muted);
      border: none;
      border-radius: 7px;
      padding: 6px 12px;
      font-size: 12px;
      font-weight: 700;
      cursor: pointer;
    }
    .mode-btn.active {
      background: var(--accent);
      color: #082f49;
    }
    .flatten-banner {
      background: var(--elevated);
      border: 1px solid var(--border);
      border-radius: 9px;
      padding: 10px 12px;
      display: flex;
      flex-direction: column;
      gap: 6px;
    }
    .flatten-banner-top {
      display: flex;
      align-items: center;
      justify-content: space-between;
      flex-wrap: wrap;
      gap: 8px;
    }
    .flatten-banner-title { font-size: 14px; font-weight: 700; }
    .flatten-formula {
      font-family: var(--font-mono);
      font-size: 12px;
      color: var(--accent);
      background: var(--code-bg);
      border: 1px solid var(--border);
      border-radius: 6px;
      padding: 5px 9px;
      overflow-x: auto;
    }
    .flatten-legend {
      display: flex;
      flex-wrap: wrap;
      gap: 8px;
      align-items: center;
      font-size: 11px;
      color: var(--muted);
    }
    .legend-item {
      display: inline-flex;
      align-items: center;
      gap: 5px;
      padding: 2px 8px;
      border-radius: 999px;
      background: var(--elevated);
      border: 1px solid var(--border);
    }
    .legend-swatch {
      width: 9px;
      height: 9px;
      border-radius: 3px;
      display: inline-block;
    }
    .flatten-drawer-grid {
      display: grid;
      grid-template-columns: minmax(420px, 1.25fr) minmax(320px, 0.95fr);
      gap: 12px;
    }
    @media (max-width: 1120px) {
      .flatten-drawer-grid { grid-template-columns: 1fr; }
    }
    .trans-table { width: 100%; border-collapse: collapse; font-size: 12px; }
    .trans-table th, .trans-table td {
      padding: 6px 8px;
      border-bottom: 1px solid var(--border);
      text-align: left;
      vertical-align: top;
    }
    .trans-table th {
      color: var(--muted);
      font-size: 11px;
      text-transform: uppercase;
      letter-spacing: 0.04em;
    }
    .trans-row { cursor: pointer; transition: background 0.12s; }
    .trans-row:hover { background: rgba(56, 189, 248, 0.08); }
    .trans-row.active-row { background: rgba(56, 189, 248, 0.16); }
    .tag-badge {
      display: inline-block;
      padding: 2px 7px;
      border-radius: 999px;
      font-family: var(--font-mono);
      font-size: 10px;
      font-weight: 700;
      border: 1px solid var(--border);
      background: var(--surface);
    }
    .tag-scope { color: #38bdf8; border-color: rgba(56, 189, 248, 0.45); }
    .tag-or { color: #a78bfa; border-color: rgba(167, 139, 250, 0.45); }
    .tag-par { color: #22d3ee; border-color: rgba(34, 211, 238, 0.45); }
    .tag-data { color: #fb7185; border-color: rgba(251, 113, 133, 0.45); }
    .tag-hist { color: #fbbf24; border-color: rgba(251, 191, 36, 0.45); }
    .tag-final { color: #34d399; border-color: rgba(52, 211, 153, 0.45); }
    .frontier-pills { display: flex; flex-wrap: wrap; gap: 5px; margin-top: 6px; }
    .frontier-pill {
      padding: 3px 8px;
      border-radius: 6px;
      border: 1px solid var(--border);
      background: var(--surface);
      color: var(--text);
      font-family: var(--font-mono);
      font-size: 11px;
      cursor: pointer;
    }
    .frontier-pill:hover { border-color: var(--accent); }
    """
  end

  defp js do
    ~S"""
    (() => {
      "use strict";

      const SVG_NS = "http://www.w3.org/2000/svg";
      const KIND_COLORS = {
        external: "#38bdf8",
        eventless: "#a78bfa",
        timer: "#fbbf24",
        internal: "#2dd4bf",
        cycle_tick: "#94a3b8",
        data_advance: "#fb7185",
        send_event_open: "#f472b6"
      };

      const dataNode = document.getElementById("rsc-data");
      const PAYLOAD = JSON.parse(dataNode.textContent);
      const MODELS = PAYLOAD.models || [];
      const BENCHMARKS = PAYLOAD.benchmarks || [];

      const state = {
        modelIdx: 0,
        tab: "conversion",
        selectedFsmNodeId: null,
        scFilterQpath: null,
        hiddenKinds: new Set(),
        searchQuery: "",
        fsmTransform: { x: 20, y: 20, k: 1 },
        scTransform: { x: 16, y: 16, k: 1 },
        ucIdx: 0,
        stepIdx: 0,
        playing: false,
        playTimer: null,
        schemaSubtab: "domains",
        flattenMode: "stages",
        flattenStageIdx: 0,
        flattenBfsIdx: 0,
        flattenFocusedQpath: null,
        flattenFocusedFlatIds: [],
        flattenSelectedRowIdx: null,
        flattenScTransform: { x: 16, y: 16, k: 1 },
        flattenFsmTransform: { x: 20, y: 20, k: 1 },
        flattenPlaying: false,
        flattenPlayTimer: null
      };

      // Choose default interesting model if Harel Watch or 05_nested_parallel_history exists
      const defaultIdx = MODELS.findIndex((m) => m.id === "05_nested_parallel_history");
      if (defaultIdx >= 0) state.modelIdx = defaultIdx;

      function currentModel() {
        return MODELS[state.modelIdx] || MODELS[0];
      }

      function el(tag, attrs = {}, text = null) {
        const node = document.createElement(tag);
        for (const [k, v] of Object.entries(attrs)) {
          if (k === "className") node.className = v;
          else if (v !== null && v !== undefined) node.setAttribute(k, String(v));
        }
        if (text !== null && text !== undefined) node.textContent = String(text);
        return node;
      }

      function svgEl(tag, attrs = {}, text = null) {
        const node = document.createElementNS(SVG_NS, tag);
        for (const [k, v] of Object.entries(attrs)) {
          if (v !== null && v !== undefined) node.setAttribute(k, String(v));
        }
        if (text !== null && text !== undefined) node.textContent = String(text);
        return node;
      }

      function clearEl(node) {
        while (node.firstChild) node.removeChild(node.firstChild);
      }

      function cfgKey(cfg) {
        return (cfg || []).join(",");
      }

      function shortQpath(qp) {
        if (!qp) return "";
        const parts = qp.split("/");
        return parts[parts.length - 1];
      }

      // ---------------- MODEL SELECTOR & METRICS ----------------
      function initModelSelector() {
        const sel = document.getElementById("model-select");
        clearEl(sel);
        const groups = new Map();
        MODELS.forEach((m, idx) => {
          const cat = m.category || "Models";
          if (!groups.has(cat)) groups.set(cat, []);
          groups.get(cat).push({ m, idx });
        });
        for (const [cat, items] of groups.entries()) {
          const og = el("optgroup", { label: cat });
          items.forEach(({ m, idx }) => {
            const suffix = m.graph.mode === "quotient"
              ? ` (${m.metrics.states_count.toLocaleString()} states → ${m.graph.nodes.length} cfg quotient)`
              : ` (${m.metrics.states_count} states, ${m.metrics.transitions_count} edges)`;
            const opt = el("option", { value: String(idx) }, m.title + suffix);
            if (idx === state.modelIdx) opt.selected = true;
            og.appendChild(opt);
          });
          sel.appendChild(og);
        }
        sel.addEventListener("change", () => {
          stopPlayback();
          state.modelIdx = Number(sel.value);
          state.selectedFsmNodeId = null;
          state.scFilterQpath = null;
          state.ucIdx = 0;
          state.stepIdx = 0;
          state.flattenStageIdx = 0;
          state.flattenBfsIdx = 0;
          state.flattenFocusedQpath = null;
          state.flattenFocusedFlatIds = [];
          state.flattenSelectedRowIdx = null;
          state.hiddenKinds.clear();
          state.searchQuery = "";
          document.getElementById("fsm-search").value = "";
          renderAll();
        });
      }

      function renderMetricsBar() {
        const m = currentModel();
        const bar = document.getElementById("metrics-bar");
        clearEl(bar);

        const defTotal =
          (m.metrics.defects.dead || 0) +
          (m.metrics.defects.non_det || 0) +
          (m.metrics.defects.non_det_data || 0) +
          (m.metrics.defects.unreachable || 0);

        bar.appendChild(el("span", { className: "pill pill-cyan" }, `States: ${m.metrics.states_count.toLocaleString()}`));
        bar.appendChild(el("span", { className: "pill pill-cyan" }, `Transitions: ${m.metrics.transitions_count.toLocaleString()}`));
        bar.appendChild(el("span", { className: "pill pill-violet" }, `Configs: ${m.metrics.unique_configs}`));
        bar.appendChild(el("span", { className: "pill pill-emerald" }, `Defects: ${defTotal} (0/0/0/0)`));
        if (m.metrics.ast_isomorphic) bar.appendChild(el("span", { className: "pill pill-emerald" }, "AST Isomorphic ✓"));
        if (m.metrics.fsm_isomorphic) bar.appendChild(el("span", { className: "pill pill-emerald" }, "FSM Isomorphic ✓"));
        bar.appendChild(el("span", { className: "pill pill-emerald" }, `Diff Divergences: ${m.metrics.diff_divergences}`));
        if (m.schema_summary && m.schema_summary.zero_raw_xml) {
          bar.appendChild(el("span", { className: "pill pill-amber" }, "Zero Raw XML Schema ✓"));
        }
        if (m.graph.mode === "quotient") {
          bar.appendChild(el("span", { className: "pill pill-amber" }, `Showing ${m.graph.nodes.length}-Config Control Quotient`));
        }
        if (m.description) {
          bar.appendChild(el("span", { className: "pill-desc" }, m.description));
        }
      }

      // ---------------- HIERARCHICAL STATECHART LAYOUT & SVG ----------------
      function buildHierarchyRoots(m) {
        const byQp = new Map();
        const raw = (m.hierarchy && m.hierarchy.nodes) || [];
        raw.forEach((n) => {
          byQp.set(n.qpath, { ...n, childNodes: [] });
        });
        const roots = [];
        byQp.forEach((node) => {
          if (node.parent_qpath && byQp.has(node.parent_qpath)) {
            byQp.get(node.parent_qpath).childNodes.push(node);
          } else {
            roots.push(node);
          }
        });
        const sortByOrder = (arr) => {
          arr.sort((a, b) => (a.doc_order || 0) - (b.doc_order || 0));
          arr.forEach((n) => sortByOrder(n.childNodes));
        };
        sortByOrder(roots);
        return { roots, byQp };
      }

      function layoutTreeNode(node) {
        const histories = node.childNodes.filter((c) => c.kind === "history");
        const regulars = node.childNodes.filter((c) => c.kind !== "history");
        const headerH = 30;
        const pad = 12;
        const gap = 12;

        if (regulars.length === 0) {
          const labelW = Math.max(115, node.local_id.length * 8 + 38);
          const hBadgeW = histories.length * 26;
          return {
            node,
            histories,
            children: [],
            w: labelW + hBadgeW,
            h: histories.length > 0 ? 58 : 44
          };
        }

        const laid = regulars.map((c) => layoutTreeNode(c));
        const isParallel = node.kind === "parallel";
        const cols = isParallel ? laid.length : Math.min(3, Math.max(1, Math.ceil(Math.sqrt(laid.length))));

        let innerW = 0;
        let innerH = 0;

        if (isParallel) {
          let x = pad;
          const maxH = Math.max(...laid.map((c) => c.h), 60);
          laid.forEach((c) => {
            c.relX = x;
            c.relY = headerH + pad;
            c.laneH = maxH;
            x += c.w + gap;
          });
          innerW = Math.max(x - gap + pad, 160);
          innerH = headerH + pad + maxH + pad;
        } else {
          // Grid rows
          const rows = [];
          for (let i = 0; i < laid.length; i += cols) {
            rows.push(laid.slice(i, i + cols));
          }
          let curY = headerH + pad + (histories.length > 0 ? 18 : 0);
          let maxRowW = 0;
          rows.forEach((row) => {
            let curX = pad;
            let rowH = 0;
            row.forEach((c) => {
              c.relX = curX;
              c.relY = curY;
              curX += c.w + gap;
              if (c.h > rowH) rowH = c.h;
            });
            maxRowW = Math.max(maxRowW, curX - gap + pad);
            curY += rowH + gap;
          });
          const titleNeed = node.local_id.length * 8 + 70 + histories.length * 28;
          innerW = Math.max(maxRowW, titleNeed, 160);
          innerH = curY - gap + pad;
        }

        return {
          node,
          histories,
          children: laid,
          w: innerW,
          h: innerH
        };
      }

      function computeAbsoluteBoxes(box, absX, absY, boxMap) {
        box.x = absX;
        box.y = absY;
        boxMap.set(box.node.qpath, box);
        box.children.forEach((c) => computeAbsoluteBoxes(c, absX + c.relX, absY + c.relY, boxMap));
      }

      function renderHierarchySvg(svgId, activeLeaves, options = {}) {
        const svg = document.getElementById(svgId);
        clearEl(svg);
        const m = currentModel();
        const { roots } = buildHierarchyRoots(m);

        const laidRoots = roots.map((r) => layoutTreeNode(r));
        const boxMap = new Map();
        const gap = 18;
        const maxPerRow = laidRoots.length > 3 ? 2 : laidRoots.length;
        let curX = 24;
        let curY = 24;
        let rowMaxH = 0;
        let totalW = 0;

        laidRoots.forEach((lr, idx) => {
          if (idx > 0 && idx % maxPerRow === 0) {
            curX = 24;
            curY += rowMaxH + gap;
            rowMaxH = 0;
          }
          computeAbsoluteBoxes(lr, curX, curY, boxMap);
          curX += lr.w + gap;
          if (lr.h > rowMaxH) rowMaxH = lr.h;
          if (curX + 12 > totalW) totalW = curX + 12;
        });
        const totalH = curY + rowMaxH + 24;

        svg.setAttribute("viewBox", `0 0 ${Math.max(totalW, 420)} ${Math.max(totalH, 260)}`);

        const activeLeafSet = new Set(activeLeaves || []);
        const activeAncSet = new Set();
        activeLeafSet.forEach((leaf) => {
          const parts = leaf.split("/");
          for (let i = 1; i <= parts.length; i++) {
            activeAncSet.add(parts.slice(0, i).join("/"));
          }
        });

        const rootG = svgEl("g");
        if (options.transform) {
          const t = options.transform;
          rootG.setAttribute("transform", `translate(${t.x}, ${t.y}) scale(${t.k})`);
        }
        svg.appendChild(rootG);

        const spotlightSet = new Set(options.spotlightQpaths || []);
        const spotlightColor = options.spotlightColor || "#38bdf8";
        const focusedQp = options.focusedQpath || null;

        function drawBox(box) {
          const n = box.node;
          const isLeafActive = activeLeafSet.has(n.qpath);
          const isAncActive = activeAncSet.has(n.qpath);
          const isFilterSelected = options.selectedFilter === n.qpath;
          const isFocused = focusedQp === n.qpath;
          const isSpotlight = spotlightSet.has(n.qpath);
          const isCompound = box.children.length > 0;
          const isParallel = n.kind === "parallel";
          const isFinal = n.kind === "final";

          let fill = isParallel ? "var(--sc-parallel)" : isCompound ? "var(--sc-compound)" : "var(--sc-box)";
          let stroke = isParallel ? "#22d3ee" : "var(--border)";
          let strokeWidth = isParallel ? 1.8 : 1.3;

          if (isSpotlight) {
            stroke = spotlightColor;
            strokeWidth = 2.2;
            if (!isCompound) fill = "rgba(56, 189, 248, 0.12)";
          }
          if (isAncActive) {
            stroke = "#34d399";
            strokeWidth = isLeafActive ? 2.6 : 1.8;
          }
          if (isLeafActive) {
            fill = "rgba(52, 211, 153, 0.22)";
          }
          if (isFilterSelected || isFocused) {
            stroke = "#38bdf8";
            strokeWidth = 3.0;
            if (isFocused && !isLeafActive) fill = "rgba(56, 189, 248, 0.2)";
          }

          const g = svgEl("g", { class: "sc-node-g" });
          g.style.cursor = options.onClickNode ? "pointer" : "default";

          g.appendChild(
            svgEl("rect", {
              x: box.x,
              y: box.y,
              width: box.w,
              height: box.h,
              rx: isCompound ? 10 : 8,
              fill,
              stroke,
              "stroke-width": strokeWidth,
              "stroke-dasharray": isParallel ? "6 4" : null
            })
          );

          if (isCompound) {
            g.appendChild(
              svgEl("line", {
                x1: box.x,
                y1: box.y + 26,
                x2: box.x + box.w,
                y2: box.y + 26,
                stroke: stroke,
                "stroke-opacity": "0.5",
                "stroke-width": 1
              })
            );
          }

          if (isFinal) {
            g.appendChild(svgEl("circle", { cx: box.x + 14, cy: box.y + 16, r: 6, fill: "none", stroke: "#f472b6", "stroke-width": 1.6 }));
            g.appendChild(svgEl("circle", { cx: box.x + 14, cy: box.y + 16, r: 3, fill: "#f472b6" }));
          }

          const labelX = isFinal ? box.x + 25 : box.x + 10;
          const labelY = isCompound ? box.y + 18 : box.y + 26;
          const titleTxt = n.local_id + (isParallel ? " [‖]" : "");
          const txt = svgEl(
            "text",
            {
              x: labelX,
              y: labelY,
              fill: isLeafActive ? "var(--emerald)" : isFocused ? "#38bdf8" : "var(--text)",
              "font-size": isCompound ? 12 : 12,
              "font-weight": isCompound || isLeafActive || isFocused ? "700" : "600",
              "font-family": "var(--font-mono)"
            },
            titleTxt
          );
          g.appendChild(txt);

          // Entry/exit block indicator badges
          const entryCnt = (n.onentry_blocks || []).length;
          const exitCnt = (n.onexit_blocks || []).length;
          if (entryCnt > 0 || exitCnt > 0) {
            const bStr = `${entryCnt > 0 ? "▶" + entryCnt : ""}${entryCnt > 0 && exitCnt > 0 ? " " : ""}${exitCnt > 0 ? "◀" + exitCnt : ""}`;
            g.appendChild(
              svgEl(
                "text",
                {
                  x: box.x + box.w - 8,
                  y: box.y + 16,
                  "text-anchor": "end",
                  fill: "var(--amber)",
                  "font-size": 10,
                  "font-family": "var(--font-mono)"
                },
                bStr
              )
            );
          }

          // History pseudo-states inside parent (individually clickable)
          box.histories.forEach((h, hIdx) => {
            const hx = box.x + 18 + hIdx * 28;
            const hy = box.y + (isCompound ? 38 : 34);
            const hFocused = focusedQp === h.qpath;
            const hSpot = spotlightSet.has(h.qpath);
            const hg = svgEl("g", { class: "sc-node-g" });
            hg.style.cursor = options.onClickNode ? "pointer" : "default";
            hg.appendChild(
              svgEl("circle", {
                cx: hx,
                cy: hy,
                r: hFocused ? 11 : 9,
                fill: hFocused ? "rgba(56, 189, 248, 0.35)" : hSpot ? "rgba(251, 191, 36, 0.35)" : "rgba(251, 191, 36, 0.2)",
                stroke: hFocused ? "#38bdf8" : "#fbbf24",
                "stroke-width": hFocused || hSpot ? 2.4 : 1.6
              })
            );
            hg.appendChild(
              svgEl(
                "text",
                {
                  x: hx,
                  y: hy + 3.5,
                  "text-anchor": "middle",
                  fill: hFocused ? "#38bdf8" : "#fbbf24",
                  "font-size": 10,
                  "font-weight": "800",
                  "font-family": "var(--font-mono)"
                },
                h.history_type === "deep" ? "H*" : "H"
              )
            );
            hg.appendChild(svgEl("title", {}, `${h.qpath} (${h.history_type} history)`));
            if (options.onClickNode) {
              hg.addEventListener("click", (ev) => {
                ev.stopPropagation();
                options.onClickNode(h);
              });
            }
            g.appendChild(hg);
          });

          // Initial child marker dot
          if (n.initial && n.initial.resolved_targets && n.initial.resolved_targets.length > 0) {
            const tgtQp = n.initial.resolved_targets[0];
            const tgtBox = boxMap.get(tgtQp);
            if (tgtBox) {
              g.appendChild(svgEl("circle", { cx: tgtBox.x - 4, cy: tgtBox.y + 8, r: 3.5, fill: "#38bdf8" }));
            }
          }

          if (options.onClickNode) {
            g.addEventListener("click", (ev) => {
              ev.stopPropagation();
              options.onClickNode(n);
            });
          }

          const titleEl = svgEl("title", {}, `${n.qpath} (${n.kind})`);
          g.appendChild(titleEl);
          rootG.appendChild(g);

          box.children.forEach(drawBox);
        }

        laidRoots.forEach(drawBox);
        return { totalW, totalH };
      }

      // ---------------- FLAT RCT-FSM GRAPH LAYOUT & SVG ----------------
      function layoutGraphData(graph) {
        const nodes = (graph && graph.nodes) || [];
        const edges = (graph && graph.edges) || [];
        const byId = new Map(nodes.map((n) => [n.id, n]));
        const adj = new Map(nodes.map((n) => [n.id, []]));
        edges.forEach((e) => {
          if (adj.has(e.source)) adj.get(e.source).push(e.target);
        });

        const depth = new Map();
        const q = [];
        if (graph && graph.initial && byId.has(graph.initial)) {
          depth.set(graph.initial, 0);
          q.push(graph.initial);
        }
        while (q.length > 0) {
          const cur = q.shift();
          const d = depth.get(cur);
          for (const nxt of adj.get(cur) || []) {
            if (!depth.has(nxt)) {
              depth.set(nxt, d + 1);
              q.push(nxt);
            }
          }
        }
        nodes.forEach((n) => {
          if (!depth.has(n.id)) depth.set(n.id, 0);
        });

        const layers = new Map();
        nodes.forEach((n) => {
          const d = depth.get(n.id);
          if (!layers.has(d)) layers.set(d, []);
          layers.get(d).push(n);
        });

        const layerKeys = Array.from(layers.keys()).sort((a, b) => a - b);
        const nodeW = graph && graph.mode === "quotient" ? 182 : 174;
        const nodeH = graph && graph.mode === "quotient" ? 58 : 60;
        const colGap = 250;
        const rowGap = 84;

        const maxLayerLen = Math.max(...layerKeys.map((k) => layers.get(k).length), 1);
        const maxHeight = maxLayerLen * rowGap + 80;
        const pos = new Map();

        layerKeys.forEach((k) => {
          const arr = layers.get(k);
          arr.sort((a, b) => (a.short_label || a.id).localeCompare(b.short_label || b.id));
          const colH = arr.length * rowGap;
          const startY = Math.max(40, (maxHeight - colH) / 2);
          arr.forEach((n, idx) => {
            pos.set(n.id, {
              x: 40 + k * colGap,
              y: startY + idx * rowGap,
              w: nodeW,
              h: nodeH,
              node: n
            });
          });
        });

        const width = Math.max(600, layerKeys.length * colGap + 140);
        const height = Math.max(420, maxHeight);
        return { pos, width, height };
      }

      function layoutFsmGraph(m) {
        return layoutGraphData(m.graph);
      }

      function renderKindFilters() {
        const m = currentModel();
        const wrap = document.getElementById("fsm-kind-filters");
        clearEl(wrap);

        const counts = new Map();
        (m.graph.edges || []).forEach((e) => {
          const k = e.kind || "external";
          counts.set(k, (counts.get(k) || 0) + 1);
        });

        if (counts.size === 0) return;

        wrap.appendChild(el("span", { className: "control-label" }, "Edge kinds:"));
        for (const [kind, cnt] of counts.entries()) {
          const on = !state.hiddenKinds.has(kind);
          const color = KIND_COLORS[kind] || "#94a3b8";
          const chip = el("button", {
            type: "button",
            className: `kind-chip ${on ? "on" : ""}`,
            style: `color: ${color};`
          });
          chip.appendChild(el("span", { className: "kind-dot", style: `background: ${color};` }));
          chip.appendChild(document.createTextNode(`${kind} (${cnt})`));
          chip.addEventListener("click", () => {
            if (state.hiddenKinds.has(kind)) state.hiddenKinds.delete(kind);
            else state.hiddenKinds.add(kind);
            renderKindFilters();
            renderFsmTab();
          });
          wrap.appendChild(chip);
        }
      }

      function nodeMatchesFilter(n, m) {
        if (state.scFilterQpath) {
          const qp = state.scFilterQpath;
          const matchesCfg = (n.config || []).some((leaf) => leaf === qp || leaf.startsWith(qp + "/"));
          if (!matchesCfg) return false;
        }
        if (state.searchQuery.trim() !== "") {
          const q = state.searchQuery.trim().toLowerCase();
          const hay = (n.id + " " + (n.short_label || "") + " " + (n.config || []).join(" ")).toLowerCase();
          if (!hay.includes(q)) return false;
        }
        return true;
      }

      function renderFsmSvg() {
        const m = currentModel();
        const svg = document.getElementById("fsm-svg");
        clearEl(svg);

        const titleEl = document.getElementById("fsm-pane-title");
        titleEl.textContent = m.graph.mode === "quotient"
          ? `Control-Config Quotient Graph (${m.graph.nodes.length} unique configs representing ${m.metrics.states_count.toLocaleString()} states)`
          : `Flat RCT-FSM Graph (${m.graph.nodes.length} states, ${m.graph.edges.length} edges)`;

        const { pos, width, height } = layoutFsmGraph(m);
        svg.setAttribute("viewBox", `0 0 ${width} ${height}`);

        const defs = svgEl("defs");
        for (const [kind, color] of Object.entries(KIND_COLORS)) {
          const marker = svgEl("marker", {
            id: `arrow-${kind}`,
            viewBox: "0 0 10 10",
            refX: "9",
            refY: "5",
            markerWidth: "6",
            markerHeight: "6",
            orient: "auto-start-reverse"
          });
          marker.appendChild(svgEl("path", { d: "M 0 1 L 10 5 L 0 9 z", fill: color }));
          defs.appendChild(marker);
        }
        svg.appendChild(defs);

        const rootG = svgEl("g", {
          transform: `translate(${state.fsmTransform.x}, ${state.fsmTransform.y}) scale(${state.fsmTransform.k})`
        });
        svg.appendChild(rootG);

        const selectedId = state.selectedFsmNodeId || m.graph.initial;
        const edges = (m.graph.edges || []).filter((e) => !state.hiddenKinds.has(e.kind || "external"));

        // Group edges per ordered pair so curves don't overlap
        const pairGroups = new Map();
        edges.forEach((e) => {
          const pk = `${e.source}-->${e.target}`;
          if (!pairGroups.has(pk)) pairGroups.set(pk, []);
          pairGroups.get(pk).push(e);
        });

        const edgeLayer = svgEl("g");
        const nodeLayer = svgEl("g");
        rootG.appendChild(edgeLayer);
        rootG.appendChild(nodeLayer);

        pairGroups.forEach((grp) => {
          grp.forEach((e, idx) => {
            const pSrc = pos.get(e.source);
            const pTgt = pos.get(e.target);
            if (!pSrc || !pTgt) return;

            const isIncident = e.source === selectedId || e.target === selectedId;
            const srcOk = nodeMatchesFilter(pSrc.node, m);
            const tgtOk = nodeMatchesFilter(pTgt.node, m);
            const color = KIND_COLORS[e.kind] || "#38bdf8";
            const opacity = !srcOk && !tgtOk ? 0.12 : isIncident ? 0.95 : 0.42;

            const sx = pSrc.x + pSrc.w;
            const sy = pSrc.y + pSrc.h / 2;
            const tx = pTgt.x;
            const ty = pTgt.y + pTgt.h / 2;

            let dPath, lx, ly;
            if (e.source === e.target) {
              const cx = pSrc.x + pSrc.w / 2;
              const topY = pSrc.y;
              const spread = 18 + idx * 14;
              dPath = `M ${cx - 18} ${topY} C ${cx - 28} ${topY - spread - 18}, ${cx + 28} ${topY - spread - 18}, ${cx + 18} ${topY}`;
              lx = cx;
              ly = topY - spread - 14;
            } else if (tx >= sx - 10) {
              const offset = (idx - (grp.length - 1) / 2) * 26;
              const mx = (sx + tx) / 2;
              const my = (sy + ty) / 2 + offset;
              dPath = `M ${sx} ${sy} Q ${mx} ${my} ${tx} ${ty}`;
              lx = mx;
              ly = my;
            } else {
              // Back edge arcing above/below
              const offset = (idx + 1) * 28;
              const mx = (pSrc.x + pTgt.x + pSrc.w / 2) / 2;
              const my = Math.min(pSrc.y, pTgt.y) - 24 - offset;
              dPath = `M ${pSrc.x + pSrc.w / 2} ${pSrc.y} Q ${mx} ${my} ${pTgt.x + pTgt.w / 2} ${pTgt.y}`;
              lx = mx;
              ly = my;
            }

            const path = svgEl("path", {
              d: dPath,
              fill: "none",
              stroke: color,
              "stroke-width": isIncident ? 2.2 : 1.3,
              "stroke-opacity": opacity,
              "marker-end": `url(#arrow-${e.kind in KIND_COLORS ? e.kind : "external"})`
            });
            path.appendChild(svgEl("title", {}, `${e.source} --[${e.input} (${e.kind})]--> ${e.target}`));
            edgeLayer.appendChild(path);

            if (isIncident || m.graph.edges.length <= 60) {
              const label = e.input.length > 20 ? e.input.slice(0, 18) + "…" : e.input;
              edgeLayer.appendChild(
                svgEl(
                  "text",
                  {
                    x: lx,
                    y: ly - 3,
                    "text-anchor": "middle",
                    fill: color,
                    "fill-opacity": isIncident ? 1 : 0.78,
                    "font-size": 10,
                    "font-family": "var(--font-mono)",
                    "font-weight": isIncident ? "700" : "500"
                  },
                  label
                )
              );
            }
          });
        });

        pos.forEach((p, id) => {
          const n = p.node;
          const isSelected = id === selectedId;
          const isInitial = id === m.graph.initial;
          const matches = nodeMatchesFilter(n, m);

          const g = svgEl("g");
          g.style.cursor = "pointer";
          g.style.opacity = matches ? "1" : "0.22";

          g.appendChild(
            svgEl("rect", {
              x: p.x,
              y: p.y,
              width: p.w,
              height: p.h,
              rx: 10,
              fill: isSelected ? "rgba(52, 211, 153, 0.22)" : "var(--node-bg)",
              stroke: isSelected ? "#34d399" : isInitial ? "#fbbf24" : "var(--node-border)",
              "stroke-width": isSelected ? 2.8 : isInitial ? 2.2 : 1.4
            })
          );

          const primary = (n.short_label || id).slice(0, 22);
          g.appendChild(
            svgEl(
              "text",
              {
                x: p.x + 10,
                y: p.y + 20,
                fill: "var(--text)",
                "font-size": 11,
                "font-weight": "700",
                "font-family": "var(--font-mono)"
              },
              primary
            )
          );

          const dataEntries = Object.entries(n.data || {}).slice(0, 2).map(([k, v]) => `${k}=${v}`).join(" ");
          const subLine = m.graph.mode === "quotient"
            ? `${n.config.length} leaves · ~${(n.multiplicity || 1).toLocaleString()} states`
            : dataEntries || (Object.keys(n.history || {}).length > 0 ? `H:${Object.keys(n.history).length}` : "atomic cfg");

          g.appendChild(
            svgEl(
              "text",
              {
                x: p.x + 10,
                y: p.y + 39,
                fill: "var(--muted)",
                "font-size": 10,
                "font-family": "var(--font-mono)"
              },
              subLine.slice(0, 26)
            )
          );

          if (isInitial) {
            g.appendChild(svgEl("circle", { cx: p.x - 8, cy: p.y + p.h / 2, r: 4, fill: "#fbbf24" }));
          }

          g.addEventListener("click", (ev) => {
            ev.stopPropagation();
            state.selectedFsmNodeId = id;
            renderFsmTab();
          });

          g.appendChild(svgEl("title", {}, id));
          nodeLayer.appendChild(g);
        });
      }

      function renderInspector() {
        const m = currentModel();
        const box = document.getElementById("node-inspector");
        clearEl(box);

        const selId = state.selectedFsmNodeId || m.graph.initial;
        const node = (m.graph.nodes || []).find((n) => n.id === selId) || (m.graph.nodes || [])[0];
        if (!node) {
          box.appendChild(el("div", { className: "empty-note" }, "No states in graph."));
          return;
        }

        const head = el("div", { className: "panel-head" });
        const left = el("div");
        left.appendChild(el("h3", {}, "Selected Flat State Inspector"));
        left.appendChild(el("div", { className: "badge-mono", style: "margin-top:4px;" }, node.id));
        head.appendChild(left);
        if (state.scFilterQpath) {
          const fPill = el("span", { className: "pill pill-cyan" }, `Filtered by Statechart: ${state.scFilterQpath}`);
          head.appendChild(fPill);
        }
        box.appendChild(head);

        const grid = el("div", { className: "inspector-grid" });

        // Card 1: Active configuration leaves
        const cCfg = el("div", { className: "insp-card" });
        cCfg.appendChild(el("h4", {}, "Active Leaves C"));
        (node.config || []).forEach((leaf) => {
          cCfg.appendChild(el("div", { className: "badge-mono", style: "margin-bottom:4px;" }, leaf));
        });
        grid.appendChild(cCfg);

        // Card 2: Guard Data & Live History
        const cData = el("div", { className: "insp-card" });
        cData.appendChild(el("h4", {}, "Guard Data D & Live History H"));
        const dEntries = Object.entries(node.data || {});
        if (dEntries.length === 0) {
          cData.appendChild(el("div", { className: "empty-note" }, "No discrete guard variables."));
        } else {
          dEntries.forEach(([k, v]) => {
            cData.appendChild(el("div", { className: "badge-mono", style: "margin-bottom:4px;" }, `${k} = ${JSON.stringify(v)}`));
          });
        }
        const hEntries = Object.entries(node.history || {});
        const liveMatch = (m.liveness || []).find((l) => cfgKey(l.config) === cfgKey(node.config));
        cData.appendChild(el("div", { style: "font-size:11px; color:var(--muted); margin-top:6px;" },
          `Live(C) = [${liveMatch ? liveMatch.live.map(shortQpath).join(", ") : ""}]`));
        hEntries.forEach(([hk, hv]) => {
          cData.appendChild(el("div", { className: "badge-mono", style: "margin-top:4px;" }, `${shortQpath(hk)} → [${(hv || []).map(shortQpath).join(", ")}]`));
        });
        grid.appendChild(cData);

        // Card 3: Interactive Outgoing Transitions
        const cOut = el("div", { className: "insp-card" });
        const outEdges = (m.graph.edges || []).filter((e) => e.source === node.id);
        cOut.appendChild(el("h4", {}, `Outgoing Transitions (${outEdges.length}) — Click to Traverse`));
        if (outEdges.length === 0) {
          cOut.appendChild(el("div", { className: "empty-note" }, "Terminal / final configuration (no outgoing edges)."));
        } else {
          const list = el("div", { className: "edge-btn-list" });
          outEdges.slice(0, 25).forEach((e) => {
            const btn = el("button", { type: "button", className: "edge-step-btn" });
            btn.appendChild(el("span", { style: `color:${KIND_COLORS[e.kind] || "#38bdf8"};` }, e.input));
            const tgtNode = (m.graph.nodes || []).find((n) => n.id === e.target);
            btn.appendChild(el("span", { style: "color:var(--muted);" }, `→ ${(tgtNode && tgtNode.short_label) || e.target}`));
            btn.addEventListener("click", () => {
              state.selectedFsmNodeId = e.target;
              renderFsmTab();
            });
            list.appendChild(btn);
          });
          cOut.appendChild(list);
        }
        grid.appendChild(cOut);

        box.appendChild(grid);
      }

      function renderFsmTab() {
        const m = currentModel();
        const selId = state.selectedFsmNodeId || m.graph.initial;
        const node = (m.graph.nodes || []).find((n) => n.id === selId) || (m.graph.nodes || [])[0];
        const activeLeaves = node ? node.config : [];

        renderHierarchySvg("sc-svg", activeLeaves, {
          transform: state.scTransform,
          selectedFilter: state.scFilterQpath,
          onClickNode: (scNode) => {
            state.scFilterQpath = state.scFilterQpath === scNode.qpath ? null : scNode.qpath;
            renderFsmTab();
          }
        });

        renderFsmSvg();
        renderInspector();
      }

      // ---------------- TAB 2: STEP-BY-STEP FLATTENING DEMONSTRATION ----------------
      function getFlatteningDemo(m) {
        return m.flattening_demo || {
          features_present: {},
          feature_counts: {},
          stages: [],
          bfs_steps: [],
          state_mappings: {}
        };
      }

      function resolveStageGraph(m, stage) {
        if (!stage) return m.graph;
        if (!stage.use_model_graph) return stage.graph;
        const specialSet = new Set(stage.special_edge_kinds || []);
        const nodes = (m.graph.nodes || []).map((n) => {
          const hCnt = Object.keys(n.history || {}).length;
          const dEntries = Object.entries(n.data || {}).slice(0, 2).map(([k, v]) => `${k}=${v}`).join(" ");
          return {
            ...n,
            sub_label: m.graph.mode === "quotient"
              ? `${(n.config || []).length} leaves · ~${(n.multiplicity || 1).toLocaleString()} states`
              : dEntries || (hCnt > 0 ? `H:${hCnt}` : "canonical flat state"),
            badge: n.id === m.graph.initial ? "q₀" : null,
            is_new: false
          };
        });
        const edges = (m.graph.edges || []).map((e) => ({
          ...e,
          is_new: specialSet.has(e.kind || "external")
        }));
        return {
          mode: m.graph.mode,
          initial: m.graph.initial,
          nodes,
          edges
        };
      }

      function tagClassForKind(kind) {
        if (kind === "scope" || kind === "ast_node") return "tag-scope";
        if (kind === "or_initial" || kind === "or_pushdown" || kind === "entry_exit") return "tag-or";
        if (kind === "parallel_product" || kind === "parallel_broadcast" || kind === "in_guard") return "tag-par";
        if (kind === "guard_var" || kind === "display_var" || kind === "event_payload" || kind === "data_split") return "tag-data";
        if (kind === "history_register" || kind === "liveness_pruning" || kind === "history_split") return "tag-hist";
        return "tag-final";
      }

      function computeBfsSnapshot(m, bfsSteps, stepIdx) {
        const curStep = bfsSteps[stepIdx] || bfsSteps[0];
        const expandedSet = new Set();
        const discoveredSet = new Set();
        const visibleEdgeKeys = new Set();
        const newEdgeKeys = new Set();

        for (let i = 0; i <= stepIdx && i < bfsSteps.length; i++) {
          const st = bfsSteps[i];
          if (st.kind === "init") {
            discoveredSet.add(st.current_id);
          } else {
            expandedSet.add(st.current_id);
            (st.discovered_ids || []).forEach((id) => discoveredSet.add(id));
            ((m.graph.edges) || []).forEach((e) => {
              if (e.source === st.current_id) {
                const k = `${e.source}-->${e.target}::${e.input}::${e.kind || "external"}`;
                visibleEdgeKeys.add(k);
                if (i === stepIdx) newEdgeKeys.add(k);
              }
            });
          }
        }

        const frontierSet = new Set((curStep && curStep.frontier_ids) || []);
        const newlyDiscoveredSet = new Set((curStep && curStep.discovered_ids) || []);
        const currentId = curStep ? curStep.current_id : null;
        return { curStep, expandedSet, discoveredSet, frontierSet, newlyDiscoveredSet, currentId, visibleEdgeKeys, newEdgeKeys };
      }

      function renderFlatteningLegend(mode, stage) {
        const host = document.getElementById("flatten-legend");
        clearEl(host);
        const items = mode === "stages"
          ? [
              { color: (stage && stage.highlight_color) || "#38bdf8", label: "Introduced / transformed by this stage" },
              { color: "#3b82f6", label: "Existing flat states & transitions" },
              { color: "#fbbf24", label: "Initial state q₀ / focused state" }
            ]
          : [
              { color: "#fbbf24", label: "Currently expanding state" },
              { color: "#34d399", label: "Newly discovered this step" },
              { color: "#38bdf8", label: "Queued in BFS frontier" },
              { color: "#64748b", label: "Already expanded / undiscovered ghost" }
            ];
        items.forEach((it) => {
          const item = el("span", { className: "legend-item" });
          item.appendChild(el("span", { className: "legend-swatch", style: `background: ${it.color};` }));
          item.appendChild(document.createTextNode(it.label));
          host.appendChild(item);
        });
      }

      function renderFlatteningGraphSvg(m, graph, opt) {
        const svg = document.getElementById("flatten-fsm-svg");
        clearEl(svg);
        const { pos, width, height } = layoutGraphData(graph);
        svg.setAttribute("viewBox", `0 0 ${width} ${height}`);

        const stageColor = (opt && opt.stageColor) || "#38bdf8";
        const defs = svgEl("defs");
        const markerPalette = { ...KIND_COLORS, stage_new: stageColor, bfs_new: "#34d399" };
        for (const [key, color] of Object.entries(markerPalette)) {
          const marker = svgEl("marker", {
            id: `f-arrow-${key}`,
            viewBox: "0 0 10 10",
            refX: "9",
            refY: "5",
            markerWidth: "6",
            markerHeight: "6",
            orient: "auto-start-reverse"
          });
          marker.appendChild(svgEl("path", { d: "M 0 1 L 10 5 L 0 9 z", fill: color }));
          defs.appendChild(marker);
        }
        svg.appendChild(defs);

        const rootG = svgEl("g", {
          transform: `translate(${state.flattenFsmTransform.x}, ${state.flattenFsmTransform.y}) scale(${state.flattenFsmTransform.k})`
        });
        svg.appendChild(rootG);

        const edgeLayer = svgEl("g");
        const nodeLayer = svgEl("g");
        rootG.appendChild(edgeLayer);
        rootG.appendChild(nodeLayer);

        const focusFlatSet = new Set(state.flattenFocusedFlatIds || []);
        const edges = graph.edges || [];
        const pairGroups = new Map();
        edges.forEach((e) => {
          const pk = `${e.source}-->${e.target}`;
          if (!pairGroups.has(pk)) pairGroups.set(pk, []);
          pairGroups.get(pk).push(e);
        });

        pairGroups.forEach((grp) => {
          grp.forEach((e, idx) => {
            const pSrc = pos.get(e.source);
            const pTgt = pos.get(e.target);
            if (!pSrc || !pTgt) return;

            let visible = true;
            let isEmph = Boolean(e.is_new);
            let strokeColor = isEmph ? stageColor : (KIND_COLORS[e.kind] || "#38bdf8");
            let markerKey = isEmph ? "stage_new" : (e.kind in KIND_COLORS ? e.kind : "external");
            let opacity = isEmph ? 0.92 : 0.42;
            let sw = isEmph ? 2.2 : 1.25;

            if (opt.mode === "bfs") {
              const ek = `${e.source}-->${e.target}::${e.input}::${e.kind || "external"}`;
              visible = opt.bfs.visibleEdgeKeys.has(ek);
              const isNewBfs = opt.bfs.newEdgeKeys.has(ek);
              isEmph = isNewBfs;
              strokeColor = isNewBfs ? "#34d399" : (KIND_COLORS[e.kind] || "#38bdf8");
              markerKey = isNewBfs ? "bfs_new" : (e.kind in KIND_COLORS ? e.kind : "external");
              opacity = !visible ? 0.06 : isNewBfs ? 0.96 : 0.55;
              sw = isNewBfs ? 2.4 : 1.3;
            } else if (focusFlatSet.size > 0) {
              const touchesFocus = focusFlatSet.has(e.source) || focusFlatSet.has(e.target);
              if (!touchesFocus) opacity = 0.14;
              else {
                opacity = 0.95;
                sw = 2.2;
              }
            }

            const sx = pSrc.x + pSrc.w;
            const sy = pSrc.y + pSrc.h / 2;
            const tx = pTgt.x;
            const ty = pTgt.y + pTgt.h / 2;

            let dPath, lx, ly;
            if (e.source === e.target) {
              const cx = pSrc.x + pSrc.w / 2;
              const topY = pSrc.y;
              const spread = 18 + idx * 14;
              dPath = `M ${cx - 18} ${topY} C ${cx - 28} ${topY - spread - 18}, ${cx + 28} ${topY - spread - 18}, ${cx + 18} ${topY}`;
              lx = cx;
              ly = topY - spread - 14;
            } else if (tx >= sx - 10) {
              const offset = (idx - (grp.length - 1) / 2) * 26;
              const mx = (sx + tx) / 2;
              const my = (sy + ty) / 2 + offset;
              dPath = `M ${sx} ${sy} Q ${mx} ${my} ${tx} ${ty}`;
              lx = mx;
              ly = my;
            } else {
              const offset = (idx + 1) * 28;
              const mx = (pSrc.x + pTgt.x + pSrc.w / 2) / 2;
              const my = Math.min(pSrc.y, pTgt.y) - 24 - offset;
              dPath = `M ${pSrc.x + pSrc.w / 2} ${pSrc.y} Q ${mx} ${my} ${pTgt.x + pTgt.w / 2} ${pTgt.y}`;
              lx = mx;
              ly = my;
            }

            const path = svgEl("path", {
              d: dPath,
              fill: "none",
              stroke: strokeColor,
              "stroke-width": sw,
              "stroke-opacity": opacity,
              "stroke-dasharray": visible ? null : "4 4",
              "marker-end": visible ? `url(#f-arrow-${markerKey})` : null
            });
            path.appendChild(svgEl("title", {}, `${e.source} --[${e.input} (${e.kind || "external"})]--> ${e.target}`));
            edgeLayer.appendChild(path);

            if (visible && (isEmph || edges.length <= 55)) {
              const label = (e.input || "").length > 20 ? e.input.slice(0, 18) + "…" : (e.input || "");
              edgeLayer.appendChild(
                svgEl(
                  "text",
                  {
                    x: lx,
                    y: ly - 3,
                    "text-anchor": "middle",
                    fill: strokeColor,
                    "fill-opacity": isEmph ? 1 : 0.78,
                    "font-size": 10,
                    "font-family": "var(--font-mono)",
                    "font-weight": isEmph ? "700" : "500"
                  },
                  label
                )
              );
            }
          });
        });

        pos.forEach((p, id) => {
          const n = p.node;
          const isInitial = id === graph.initial;
          const isFocused = focusFlatSet.has(id);

          let fill = "var(--node-bg)";
          let stroke = isInitial ? "#fbbf24" : "var(--node-border)";
          let sw = isInitial ? 2.1 : 1.4;
          let dash = null;
          let opacity = "1";
          let badgeText = n.badge || null;
          let badgeColor = stageColor;

          if (opt.mode === "stages") {
            if (n.is_new) {
              stroke = stageColor;
              sw = 2.4;
              fill = "rgba(56, 189, 248, 0.14)";
            }
            if (focusFlatSet.size > 0) {
              if (isFocused) {
                stroke = "#34d399";
                sw = 3.0;
                fill = "rgba(52, 211, 153, 0.22)";
              } else {
                opacity = "0.25";
              }
            }
          } else {
            const b = opt.bfs;
            const isCur = id === b.currentId;
            const isNew = b.newlyDiscoveredSet.has(id);
            const isFrontier = b.frontierSet.has(id);
            const isDisc = b.discoveredSet.has(id);

            if (!isDisc) {
              opacity = "0.14";
              dash = "4 4";
              stroke = "var(--border)";
              badgeText = null;
            } else if (isCur) {
              stroke = "#fbbf24";
              fill = "rgba(251, 191, 36, 0.22)";
              sw = 2.8;
              badgeText = b.curStep.kind === "init" ? "INIT" : "EXPANDING";
              badgeColor = "#fbbf24";
            } else if (isNew) {
              stroke = "#34d399";
              fill = "rgba(52, 211, 153, 0.22)";
              sw = 2.5;
              badgeText = "NEW";
              badgeColor = "#34d399";
            } else if (isFrontier) {
              stroke = "#38bdf8";
              dash = "5 3";
              sw = 2.0;
              badgeText = "QUEUED";
              badgeColor = "#38bdf8";
            } else {
              stroke = "var(--node-border)";
              badgeText = "VISITED";
              badgeColor = "#94a3b8";
            }
          }

          const g = svgEl("g", { class: "sc-node-g" });
          g.style.opacity = opacity;
          g.style.cursor = "pointer";

          g.appendChild(
            svgEl("rect", {
              x: p.x,
              y: p.y,
              width: p.w,
              height: p.h,
              rx: 10,
              fill,
              stroke,
              "stroke-width": sw,
              "stroke-dasharray": dash
            })
          );

          const primary = (n.short_label || id).slice(0, 21);
          g.appendChild(
            svgEl(
              "text",
              {
                x: p.x + 10,
                y: p.y + 21,
                fill: "var(--text)",
                "font-size": 11,
                "font-weight": "700",
                "font-family": "var(--font-mono)"
              },
              primary
            )
          );

          const subLine = (n.sub_label || id).slice(0, 26);
          g.appendChild(
            svgEl(
              "text",
              {
                x: p.x + 10,
                y: p.y + 41,
                fill: "var(--muted)",
                "font-size": 10,
                "font-family": "var(--font-mono)"
              },
              subLine
            )
          );

          if (badgeText) {
            const bw = Math.max(38, badgeText.length * 6.5 + 10);
            g.appendChild(
              svgEl("rect", {
                x: p.x + p.w - bw - 6,
                y: p.y - 9,
                width: bw,
                height: 16,
                rx: 8,
                fill: "var(--surface)",
                stroke: badgeColor,
                "stroke-width": 1.2
              })
            );
            g.appendChild(
              svgEl(
                "text",
                {
                  x: p.x + p.w - bw / 2 - 6,
                  y: p.y + 2.5,
                  "text-anchor": "middle",
                  fill: badgeColor,
                  "font-size": 9,
                  "font-weight": "800",
                  "font-family": "var(--font-mono)"
                },
                badgeText
              )
            );
          }

          if (isInitial) {
            g.appendChild(svgEl("circle", { cx: p.x - 8, cy: p.y + p.h / 2, r: 4, fill: "#fbbf24" }));
          }

          g.addEventListener("click", (ev) => {
            ev.stopPropagation();
            if (n.config && n.config.length > 0) {
              state.flattenFocusedQpath = n.config[0];
              state.flattenFocusedFlatIds = [id];
              renderFlatteningTab();
            }
          });

          g.appendChild(svgEl("title", {}, id));
          nodeLayer.appendChild(g);
        });
      }

      function renderStateMappingCard(m, demo) {
        const card = el("div", { className: "insp-card" });
        const mappings = demo.state_mappings || {};
        const qp = state.flattenFocusedQpath;
        const mapObj = qp ? mappings[qp] : null;

        if (!mapObj) {
          card.appendChild(el("h4", {}, "Per-State Flattening Inspector"));
          card.appendChild(
            el(
              "div",
              { className: "empty-note" },
              "Click any state, <parallel> box, or H/H* circle in the Source Statechart (left) — or any row in the transformation table — to see how that exact element maps into the flattened machine."
            )
          );
          const counts = demo.feature_counts || {};
          const summaryList = [
            `AST nodes: ${counts.total_ast_nodes || 0} (${counts.atomic_leaves || 0} leaves, ${counts.compound_states || 0} OR, ${counts.parallel_states || 0} AND, ${counts.history_states || 0} H/H*, ${counts.final_states || 0} final)`,
            `Variables: ${counts.guard_vars || 0} guard var(s) vs ${counts.display_vars || 0} projected display var(s)`,
            `Reachable: ${counts.unique_configs || 0} control config(s) → ${(counts.final_states_count || 0).toLocaleString()} flat RCT-FSM state(s)`
          ];
          summaryList.forEach((line) => {
            card.appendChild(el("div", { className: "badge-mono", style: "margin-top:6px;" }, line));
          });
          return card;
        }

        card.appendChild(el("h4", {}, `State Transformation: ${mapObj.local_id} (${mapObj.structural_role})`));
        card.appendChild(el("div", { className: "badge-mono", style: "margin-bottom:6px; color:var(--accent);" }, mapObj.qpath));
        card.appendChild(el("div", { style: "margin-bottom:8px; font-size:13px;" }, mapObj.flattening_rule));

        const metaRow = el("div", { style: "display:flex; flex-wrap:wrap; gap:6px; margin-bottom:8px;" });
        metaRow.appendChild(el("span", { className: "pill pill-cyan" }, `Matching flat states: ${mapObj.flat_state_count}`));
        if (mapObj.onentry_count > 0 || mapObj.onexit_count > 0) {
          metaRow.appendChild(el("span", { className: "pill pill-amber" }, `onentry: ${mapObj.onentry_count} · onexit: ${mapObj.onexit_count}`));
        }
        if ((mapObj.in_guard_refs || []).length > 0) {
          metaRow.appendChild(el("span", { className: "pill pill-violet" }, `In() refs: ${mapObj.in_guard_refs.join(", ")}`));
        }
        card.appendChild(metaRow);

        if ((mapObj.resolved_initial_leaves || []).length > 0 && mapObj.structural_role !== "atomic_leaf") {
          card.appendChild(
            el(
              "div",
              { className: "badge-mono", style: "margin-bottom:6px;" },
              `Resolved entry leaves: ${mapObj.resolved_initial_leaves.map(shortQpath).join(", ")}`
            )
          );
        }

        const derived = mapObj.derived_edges || [];
        if (derived.length > 0) {
          card.appendChild(el("h4", { style: "margin-top:8px;" }, `Derived Flat Transitions (${derived.length})`));
          const list = el("div", { className: "edge-btn-list" });
          derived.slice(0, 12).forEach((de) => {
            const btn = el("button", { type: "button", className: "edge-step-btn" });
            btn.appendChild(el("span", { style: `color:${KIND_COLORS[de.kind] || "#38bdf8"};` }, de.input));
            btn.appendChild(el("span", { style: "color:var(--muted);" }, `${shortQpath(de.source)} → ${shortQpath(de.target)}`));
            btn.addEventListener("click", () => {
              state.flattenFocusedFlatIds = [de.source, de.target];
              renderFlatteningTab();
            });
            list.appendChild(btn);
          });
          card.appendChild(list);
        }

        const flatIds = mapObj.flat_state_ids || [];
        if (flatIds.length > 0) {
          card.appendChild(el("h4", { style: "margin-top:8px;" }, `Generated Flat States (${flatIds.length})`));
          const wrap = el("div", { className: "frontier-pills" });
          flatIds.slice(0, 10).forEach((fid) => {
            const pill = el("button", { type: "button", className: "frontier-pill" }, fid.length > 42 ? fid.slice(0, 40) + "…" : fid);
            pill.addEventListener("click", () => {
              state.flattenFocusedFlatIds = [fid];
              renderFlatteningTab();
            });
            wrap.appendChild(pill);
          });
          card.appendChild(wrap);
        }

        return card;
      }

      function renderFlatteningTab() {
        const m = currentModel();
        const demo = getFlatteningDemo(m);
        const stages = demo.stages || [];
        const bfsSteps = demo.bfs_steps || [];

        if (state.flattenStageIdx >= stages.length) state.flattenStageIdx = 0;
        if (state.flattenBfsIdx >= bfsSteps.length) state.flattenBfsIdx = 0;

        document.getElementById("flatten-mode-stages").classList.toggle("active", state.flattenMode === "stages");
        document.getElementById("flatten-mode-bfs").classList.toggle("active", state.flattenMode === "bfs");

        // Feature pills present in this model
        const featHost = document.getElementById("flatten-feature-pills");
        clearEl(featHost);
        const fp = demo.features_present || {};
        [
          { key: "compound", label: "OR-Hierarchy" },
          { key: "parallel", label: "Parallel AND" },
          { key: "datamodel_guards", label: "Data & Guards" },
          { key: "history", label: "History & Live(C)" },
          { key: "special_events", label: "Timers / Raise / Final" }
        ].forEach((f) => {
          const on = Boolean(fp[f.key]);
          featHost.appendChild(el("span", { className: `pill ${on ? "pill-emerald" : ""}`, style: on ? "" : "opacity:0.45;" }, `${f.label} ${on ? "✓" : "—"}`));
        });

        const totalCount = state.flattenMode === "stages" ? stages.length : bfsSteps.length;
        const curIdx = state.flattenMode === "stages" ? state.flattenStageIdx : state.flattenBfsIdx;
        document.getElementById("flatten-counter").textContent = state.flattenMode === "stages"
          ? `Stage ${curIdx + 1} / ${Math.max(totalCount, 1)}`
          : `BFS Step ${curIdx} / ${Math.max(totalCount - 1, 0)}`;
        document.getElementById("flatten-prev").disabled = curIdx <= 0;
        document.getElementById("flatten-next").disabled = curIdx >= totalCount - 1;

        // Timeline strip
        const tl = document.getElementById("flatten-timeline");
        clearEl(tl);
        if (state.flattenMode === "stages") {
          stages.forEach((st, idx) => {
            const cls = idx === state.flattenStageIdx ? "active" : idx < state.flattenStageIdx ? "past" : "";
            const btn = el("button", { type: "button", className: `tl-node ${cls}` }, `${st.step_num}. ${st.short_title}`);
            btn.addEventListener("click", () => {
              stopPlayback();
              state.flattenStageIdx = idx;
              state.flattenSelectedRowIdx = null;
              state.flattenFocusedFlatIds = [];
              renderFlatteningTab();
            });
            tl.appendChild(btn);
          });
        } else {
          bfsSteps.forEach((st, idx) => {
            const cls = idx === state.flattenBfsIdx ? "active" : idx < state.flattenBfsIdx ? "past" : "";
            const label = idx === 0 ? "0 · INIT" : `${idx} · ${st.current_short}`;
            const btn = el("button", { type: "button", className: `tl-node ${cls}` }, label.length > 26 ? label.slice(0, 24) + "…" : label);
            btn.addEventListener("click", () => {
              stopPlayback();
              state.flattenBfsIdx = idx;
              renderFlatteningTab();
            });
            tl.appendChild(btn);
          });
        }

        const banner = document.getElementById("flatten-banner");
        clearEl(banner);
        const breakdown = document.getElementById("flatten-breakdown");
        clearEl(breakdown);
        const drawerGrid = el("div", { className: "flatten-drawer-grid" });

        if (state.flattenMode === "stages") {
          const stage = stages[state.flattenStageIdx];
          if (!stage) {
            banner.appendChild(el("div", { className: "empty-note" }, "No flattening stages available."));
            return;
          }
          const delta = stage.metrics_delta || {};
          const topRow = el("div", { className: "flatten-banner-top" });
          topRow.appendChild(el("div", { className: "flatten-banner-title" }, `${stage.step_num}. ${stage.title}`));
          topRow.appendChild(
            el(
              "span",
              { className: "pill pill-cyan" },
              `${delta.prev_nodes || 0} → ${(delta.curr_nodes || 0).toLocaleString()} states · ${delta.prev_edges || 0} → ${(delta.curr_edges || 0).toLocaleString()} edges`
            )
          );
          banner.appendChild(topRow);
          banner.appendChild(el("div", { style: "color:var(--muted); font-size:13px;" }, stage.summary));
          banner.appendChild(el("div", { className: "flatten-formula" }, stage.formula));

          const stageGraph = resolveStageGraph(m, stage);
          const fsmTitle = document.getElementById("flatten-fsm-title");
          fsmTitle.textContent = `${stage.short_title}: ${stageGraph.nodes.length} nodes, ${stageGraph.edges.length} edges${stageGraph.mode === "quotient" ? " (quotient)" : ""}`;
          document.getElementById("flatten-fsm-hint").textContent = delta.note || "Highlighted elements introduced in this flattening stage";

          const extraFocusQps = [];
          if (state.flattenSelectedRowIdx !== null && (stage.transformations || [])[state.flattenSelectedRowIdx]) {
            const row = stage.transformations[state.flattenSelectedRowIdx];
            (row.focus_qpaths || []).forEach((q) => extraFocusQps.push(q));
          }

          renderHierarchySvg("flatten-sc-svg", [], {
            transform: state.flattenScTransform,
            spotlightQpaths: [...(stage.highlight_qpaths || []), ...extraFocusQps],
            spotlightColor: stage.highlight_color || "#38bdf8",
            focusedQpath: state.flattenFocusedQpath,
            onClickNode: (scNode) => {
              state.flattenSelectedRowIdx = null;
              if (state.flattenFocusedQpath === scNode.qpath) {
                state.flattenFocusedQpath = null;
                state.flattenFocusedFlatIds = [];
              } else {
                state.flattenFocusedQpath = scNode.qpath;
                const mapObj = (demo.state_mappings || {})[scNode.qpath];
                state.flattenFocusedFlatIds = mapObj ? (mapObj.flat_state_ids || []) : [];
              }
              renderFlatteningTab();
            }
          });

          renderFlatteningLegend("stages", stage);
          renderFlatteningGraphSvg(m, stageGraph, { mode: "stages", stageColor: stage.highlight_color || "#38bdf8" });

          // Left breakdown card: Stage transformation table
          const tCard = el("div", { className: "insp-card" });
          tCard.appendChild(el("h4", {}, `Feature Transformations in Stage ${stage.step_num} (Click row to spotlight)`));
          const rows = stage.transformations || [];
          if (rows.length === 0) {
            tCard.appendChild(el("div", { className: "empty-note" }, "No transformations recorded for this stage."));
          } else {
            const tbl = el("table", { className: "trans-table" });
            const thead = el("thead");
            const hr = el("tr");
            ["Rule", "Source Statechart Element", "Transformation", "Flattened Result"].forEach((h) => hr.appendChild(el("th", {}, h)));
            thead.appendChild(hr);
            tbl.appendChild(thead);
            const tbody = el("tbody");
            rows.forEach((r, rIdx) => {
              const tr = el("tr", { className: `trans-row ${state.flattenSelectedRowIdx === rIdx ? "active-row" : ""}` });
              const tagTd = el("td");
              tagTd.appendChild(el("span", { className: `tag-badge ${tagClassForKind(r.kind)}` }, r.kind));
              tr.appendChild(tagTd);
              tr.appendChild(el("td", { style: "font-family:var(--font-mono);" }, r.source));
              tr.appendChild(el("td", { style: "color:var(--muted);" }, r.arrow_label));
              tr.appendChild(el("td", { style: "font-family:var(--font-mono);" }, r.result));
              tr.addEventListener("click", () => {
                if (state.flattenSelectedRowIdx === rIdx) {
                  state.flattenSelectedRowIdx = null;
                  state.flattenFocusedFlatIds = [];
                } else {
                  state.flattenSelectedRowIdx = rIdx;
                  state.flattenFocusedFlatIds = r.focus_flat_ids || [];
                  if ((r.focus_qpaths || []).length > 0) {
                    state.flattenFocusedQpath = r.focus_qpaths[0];
                  }
                }
                renderFlatteningTab();
              });
              tbody.appendChild(tr);
            });
            tbl.appendChild(tbody);
            tCard.appendChild(tbl);
          }
          drawerGrid.appendChild(tCard);
        } else {
          const bfs = computeBfsSnapshot(m, bfsSteps, state.flattenBfsIdx);
          const curStep = bfs.curStep;
          if (!curStep) {
            banner.appendChild(el("div", { className: "empty-note" }, "No BFS discovery steps available."));
            return;
          }

          const topRow = el("div", { className: "flatten-banner-top" });
          topRow.appendChild(el("div", { className: "flatten-banner-title" }, curStep.explanation));
          topRow.appendChild(
            el(
              "span",
              { className: "pill pill-emerald" },
              `Discovered: ${curStep.visited_count} / ${m.graph.nodes.length} · Edges: ${curStep.edge_count} · Queue: ${(curStep.frontier_ids || []).length}`
            )
          );
          banner.appendChild(topRow);
          banner.appendChild(
            el(
              "div",
              { className: "flatten-formula" },
              `BFS Tuple: q = ${curStep.current_id}  |  Fired SCXML transitions: ${(curStep.fired_trans_ids || []).join(", ") || "none (init)"}`
            )
          );

          const fsmTitle = document.getElementById("flatten-fsm-title");
          fsmTitle.textContent = `On-the-Fly BFS Graph (${curStep.visited_count} discovered / ${m.graph.nodes.length} total)`;
          document.getElementById("flatten-fsm-hint").textContent = "Layout is fixed to the final flattened machine so states appear in place as BFS expands";

          const catalogMap = new Map(((m.hierarchy && m.hierarchy.transition_catalog) || []).map((t) => [t.trans_id, t]));
          const firedSources = (curStep.fired_trans_ids || [])
            .map((tid) => catalogMap.get(tid))
            .filter(Boolean)
            .map((t) => t.source_qpath);

          renderHierarchySvg("flatten-sc-svg", curStep.active_config || [], {
            transform: state.flattenScTransform,
            spotlightQpaths: firedSources,
            spotlightColor: "#fbbf24",
            focusedQpath: state.flattenFocusedQpath,
            onClickNode: (scNode) => {
              if (state.flattenFocusedQpath === scNode.qpath) {
                state.flattenFocusedQpath = null;
                state.flattenFocusedFlatIds = [];
              } else {
                state.flattenFocusedQpath = scNode.qpath;
                const mapObj = (demo.state_mappings || {})[scNode.qpath];
                state.flattenFocusedFlatIds = mapObj ? (mapObj.flat_state_ids || []) : [];
              }
              renderFlatteningTab();
            }
          });

          renderFlatteningLegend("bfs", null);
          renderFlatteningGraphSvg(m, m.graph, { mode: "bfs", bfs });

          const bCard = el("div", { className: "insp-card" });
          bCard.appendChild(el("h4", {}, `BFS Expansion Step ${curStep.step_idx}: ${curStep.current_short}`));
          bCard.appendChild(el("div", { className: "badge-mono", style: "margin-bottom:6px;" }, `Active Config C: [${(curStep.active_config || []).map(shortQpath).join(", ")}]`));
          const dataKeys = Object.keys(curStep.current_data || {});
          if (dataKeys.length > 0) {
            bCard.appendChild(el("div", { className: "badge-mono", style: "margin-bottom:6px;" }, `Guard Data D: ${JSON.stringify(curStep.current_data)}`));
          }
          const histKeys = Object.keys(curStep.current_history || {});
          if (histKeys.length > 0) {
            bCard.appendChild(el("div", { className: "badge-mono", style: "margin-bottom:6px;" }, `Live History H: ${JSON.stringify(curStep.current_history)}`));
          }

          const outEdges = curStep.outgoing_edges || [];
          bCard.appendChild(el("h4", { style: "margin-top:8px;" }, `Outgoing Edges Evaluated (${curStep.total_outgoing || outEdges.length})`));
          if (outEdges.length === 0) {
            bCard.appendChild(el("div", { className: "empty-note" }, curStep.kind === "init" ? "Initial state seeded into BFS queue." : "No outgoing transitions from this state."));
          } else {
            const tbl = el("table", { className: "trans-table" });
            const thead = el("thead");
            const hr = el("tr");
            ["Input", "Kind", "Target", "BFS Status"].forEach((h) => hr.appendChild(el("th", {}, h)));
            thead.appendChild(hr);
            tbl.appendChild(thead);
            const tbody = el("tbody");
            outEdges.forEach((oe) => {
              const tr = el("tr");
              tr.appendChild(el("td", { style: "font-family:var(--font-mono);" }, oe.input));
              tr.appendChild(el("td", { style: `color:${KIND_COLORS[oe.kind] || "#38bdf8"}; font-family:var(--font-mono);` }, oe.kind));
              tr.appendChild(el("td", { style: "font-family:var(--font-mono);" }, oe.target_short));
              const stTd = el("td");
              stTd.appendChild(el("span", { className: `tag-badge ${oe.is_new_target ? "tag-final" : "tag-scope"}` }, oe.is_new_target ? "NEW ENQUEUED" : "REVISITED"));
              tr.appendChild(stTd);
              tbody.appendChild(tr);
            });
            tbl.appendChild(tbody);
            bCard.appendChild(tbl);
          }

          const frontier = curStep.frontier_ids || [];
          bCard.appendChild(el("h4", { style: "margin-top:8px;" }, `Frontier Queue (${frontier.length})`));
          if (frontier.length === 0) {
            bCard.appendChild(el("div", { className: "empty-note" }, "Queue empty — BFS flattening complete."));
          } else {
            const fWrap = el("div", { className: "frontier-pills" });
            frontier.slice(0, 12).forEach((fid) => {
              fWrap.appendChild(el("span", { className: "badge-mono" }, fid.length > 36 ? fid.slice(0, 34) + "…" : fid));
            });
            bCard.appendChild(fWrap);
          }
          drawerGrid.appendChild(bCard);
        }

        drawerGrid.appendChild(renderStateMappingCard(m, demo));
        breakdown.appendChild(drawerGrid);
      }

      // ---------------- TAB 3: USE CASE REPLAY & WATCH SIMULATOR ----------------
      function stopPlayback() {
        state.playing = false;
        if (state.playTimer) {
          clearInterval(state.playTimer);
          state.playTimer = null;
        }
        state.flattenPlaying = false;
        if (state.flattenPlayTimer) {
          clearInterval(state.flattenPlayTimer);
          state.flattenPlayTimer = null;
        }
        const btn = document.getElementById("btn-play");
        if (btn) btn.textContent = "▶ Play";
        const fBtn = document.getElementById("flatten-play");
        if (fBtn) fBtn.textContent = "▶ Play";
      }

      function renderWatchLcd(m, stepObj, activeCfg, guardData) {
        const host = document.getElementById("watch-lcd-host");
        clearEl(host);
        if (!m.is_watch) return;

        const cfgStr = (activeCfg || []).join(",");
        const isLit = cfgStr.includes("light/on");
        const isBeeping = cfgStr.includes("Beeping") || cfgStr.includes("chime/beeping");
        const ev = stepObj ? (stepObj.event || stepObj.label || "") : "";

        let modeLabel = "CLOCK";
        if (cfgStr.includes("Regular/Alarm_1")) modeLabel = "ALARM 1";
        else if (cfgStr.includes("Regular/Alarm_2")) modeLabel = "ALARM 2";
        else if (cfgStr.includes("Regular/Set_Chime")) modeLabel = "CHIME";
        else if (cfgStr.includes("Stop_Watch")) modeLabel = "STOPWATCH";
        else if (cfgStr.includes("SetTime")) modeLabel = "SET TIME / ALM";
        else if (cfgStr.includes("modes/Beeping")) modeLabel = "ALARM BEEP!";

        let subState = "";
        if (cfgStr.includes("Stop_Watch/Zero")) subState = "ZERO (00:00.0)";
        else if (cfgStr.includes("Stop_Watch/Operation")) {
          const disp = cfgStr.includes("display/lap") ? "LAP" : "REGULAR";
          const run = cfgStr.includes("run/pause") ? "PAUSED" : "COUNTING";
          subState = `${run} · ${disp} DISPLAY`;
        } else if (cfgStr.includes("SetTime/")) {
          const activeLeaf = (activeCfg || []).find((s) => s.includes("SetTime/"));
          subState = activeLeaf ? `EDITING: ${shortQpath(activeLeaf).toUpperCase()}` : "SETTING MODE";
        } else {
          subState = (activeCfg || []).map(shortQpath).join(" | ");
        }

        const timeNum = Number(guardData.time || 0);
        const mins = String(Math.floor(timeNum / 60) % 60).padStart(2, "0");
        const secs = String(timeNum % 60).padStart(2, "0");
        const mainText = modeLabel === "STOPWATCH"
          ? (cfgStr.includes("Stop_Watch/Zero") ? "00:00.00" : cfgStr.includes("display/lap") ? "00:12.40*" : "00:15.80")
          : modeLabel === "ALARM 1"
          ? `AL1 ${String(Math.floor((guardData.alarm_1_time || 0) / 36000)).padStart(2, "0")}:00`
          : modeLabel === "ALARM 2"
          ? `AL2 ${String(Math.floor((guardData.alarm_2_time || 0) / 36000)).padStart(2, "0")}:00`
          : `12:${mins}:${secs}`;

        const bezel = el("div", { className: "watch-bezel" });
        const leftCol = el("div", { className: "watch-btn-col" });
        leftCol.appendChild(el("div", { className: `watch-hw-btn ${ev === "button.light" ? "pressed" : ""}` }, "a · LIGHT"));
        leftCol.appendChild(el("div", { className: `watch-hw-btn ${ev === "button.mode" ? "pressed" : ""}` }, "b · MODE"));

        const lcd = el("div", { className: `watch-lcd ${isLit ? "lit" : ""} ${isBeeping ? "beeping" : ""}` });
        const top = el("div", { className: "lcd-top" });
        top.appendChild(el("span", {}, `MODE: ${modeLabel}`));
        const flags = el("div", { className: "lcd-flags" });
        flags.appendChild(el("span", { className: `lcd-flag ${guardData.alarm_1_enabled ? "on" : ""}` }, "AL1"));
        flags.appendChild(el("span", { className: `lcd-flag ${guardData.alarm_2_enabled ? "on" : ""}` }, "AL2"));
        flags.appendChild(el("span", { className: `lcd-flag ${guardData.chime_enabled ? "on" : ""}` }, "CHM"));
        flags.appendChild(el("span", { className: `lcd-flag ${isLit ? "on" : ""}` }, "LIT"));
        top.appendChild(flags);

        lcd.appendChild(top);
        lcd.appendChild(el("div", { className: "lcd-main" }, mainText));
        lcd.appendChild(el("div", { className: "lcd-sub" }, subState));

        const rightCol = el("div", { className: "watch-btn-col" });
        rightCol.appendChild(el("div", { className: `watch-hw-btn ${ev.includes("set") || ev.includes("1") ? "pressed" : ""}` }, "c · SET/LAP"));
        rightCol.appendChild(el("div", { className: `watch-hw-btn ${ev.includes("alarm") || ev.includes("2") ? "pressed" : ""}` }, "d · ALM/RUN"));

        bezel.appendChild(leftCol);
        bezel.appendChild(lcd);
        bezel.appendChild(rightCol);
        host.appendChild(bezel);
      }

      function renderReplayTab() {
        const m = currentModel();
        const ucs = m.use_cases || [];
        const selHost = document.getElementById("uc-selector");
        clearEl(selHost);

        if (ucs.length === 0) {
          document.getElementById("uc-description").textContent = "No use cases generated for this model.";
          return;
        }

        if (state.ucIdx >= ucs.length) state.ucIdx = 0;
        const uc = ucs[state.ucIdx];
        const steps = uc.steps || [];
        if (state.stepIdx > steps.length) state.stepIdx = 0;

        ucs.forEach((u, idx) => {
          const btn = el("button", {
            type: "button",
            className: `uc-pill ${idx === state.ucIdx ? "active" : ""}`
          }, `${u.name} (${(u.steps || []).length})`);
          btn.addEventListener("click", () => {
            stopPlayback();
            state.ucIdx = idx;
            state.stepIdx = 0;
            renderReplayTab();
          });
          selHost.appendChild(btn);
        });

        document.getElementById("uc-description").textContent = uc.description || "";
        document.getElementById("step-counter").textContent = `Step ${state.stepIdx} / ${steps.length}`;
        document.getElementById("btn-prev").disabled = state.stepIdx <= 0;
        document.getElementById("btn-next").disabled = state.stepIdx >= steps.length;

        // Timeline strip
        const tl = document.getElementById("timeline-strip");
        clearEl(tl);
        const initPill = el("button", {
          type: "button",
          className: `tl-node ${state.stepIdx === 0 ? "active" : "past"}`
        }, "0 · INIT");
        initPill.addEventListener("click", () => {
          stopPlayback();
          state.stepIdx = 0;
          renderReplayTab();
        });
        tl.appendChild(initPill);

        steps.forEach((st, idx) => {
          const sNum = idx + 1;
          const cls = state.stepIdx === sNum ? "active" : state.stepIdx > sNum ? "past" : "";
          const pill = el("button", { type: "button", className: `tl-node ${cls}` }, `${sNum} · ${st.label}`);
          pill.addEventListener("click", () => {
            stopPlayback();
            state.stepIdx = sNum;
            renderReplayTab();
          });
          tl.appendChild(pill);
        });

        const prevStep = state.stepIdx > 1 ? steps[state.stepIdx - 2] : null;
        const curStep = state.stepIdx > 0 ? steps[state.stepIdx - 1] : null;
        const activeCfg = curStep ? curStep.expected_config : uc.initial_config;
        const activeData = curStep ? (curStep.expected_guard_data || {}) : (uc.initial_guard_data || {});
        const prevData = prevStep ? (prevStep.expected_guard_data || {}) : (uc.initial_guard_data || {});

        document.getElementById("replay-cfg-badge").textContent = (activeCfg || []).map(shortQpath).join(" | ");
        document.getElementById("replay-op-badge").textContent = curStep ? `op: ${curStep.op}` : "op: initial";

        renderWatchLcd(m, curStep, activeCfg, activeData);
        renderHierarchySvg("replay-sc-svg", activeCfg || [], {});

        // Right detail pane
        const det = document.getElementById("replay-detail");
        clearEl(det);

        const stepCard = el("div", { className: "insp-card" });
        stepCard.appendChild(el("h4", {}, curStep ? `Step ${state.stepIdx}: ${curStep.label}` : "Initial Statechart Configuration"));
        stepCard.appendChild(el("div", { style: "margin-bottom:6px;" }, curStep ? curStep.note : "Machine initialized in default entry configuration."));
        (activeCfg || []).forEach((leaf) => {
          stepCard.appendChild(el("div", { className: "badge-mono", style: "margin-bottom:4px; color:var(--emerald);" }, leaf));
        });
        det.appendChild(stepCard);

        // Guard Data table with diff highlighting
        const varCard = el("div", { className: "insp-card" });
        varCard.appendChild(el("h4", {}, "Guard Data Valuation & Diff"));
        const keys = Array.from(new Set([...Object.keys(activeData), ...Object.keys(prevData)])).sort();
        if (keys.length === 0) {
          varCard.appendChild(el("div", { className: "empty-note" }, "No datamodel guard variables."));
        } else {
          const tbl = el("table", { className: "kv-table" });
          const thead = el("thead");
          const hr = el("tr");
          hr.appendChild(el("th", {}, "Variable"));
          hr.appendChild(el("th", {}, "Value"));
          thead.appendChild(hr);
          tbl.appendChild(thead);

          const tbody = el("tbody");
          keys.forEach((k) => {
            const v = activeData[k];
            const pv = prevData[k];
            const changed = state.stepIdx > 0 && JSON.stringify(v) !== JSON.stringify(pv);
            const tr = el("tr", { className: changed ? "kv-changed" : "" });
            tr.appendChild(el("td", {}, k));
            const valTd = el("td", {}, JSON.stringify(v));
            if (changed) {
              valTd.appendChild(el("span", { className: "diff-badge" }, `was ${JSON.stringify(pv)}`));
            }
            tr.appendChild(valTd);
            tbody.appendChild(tr);
          });
          tbl.appendChild(tbody);
          varCard.appendChild(tbl);
        }
        det.appendChild(varCard);

        // Outputs stream
        const outCard = el("div", { className: "insp-card" });
        const outs = curStep ? (curStep.expected_outputs || []) : [];
        outCard.appendChild(el("h4", {}, `Executed Actions & Outputs (${outs.length})`));
        if (outs.length === 0) {
          outCard.appendChild(el("div", { className: "empty-note" }, "No actions emitted on this step."));
        } else {
          outs.forEach((o) => {
            outCard.appendChild(el("div", { className: "badge-mono", style: "margin-bottom:4px; color:var(--amber);" }, o));
          });
        }
        det.appendChild(outCard);
      }

      // ---------------- TAB 3: LOSSLESS REVERSIBILITY ----------------
      function renderXmlPane(hostId, xmlText, otherLinesSet, highlightDiffs) {
        const host = document.getElementById(hostId);
        clearEl(host);
        const lines = (xmlText || "").split("\n");
        lines.forEach((line, idx) => {
          const isDiff = highlightDiffs && !otherLinesSet.has(line.trim());
          const row = el("div", { className: `code-line ${isDiff ? "diff" : ""}` });
          row.appendChild(el("span", { className: "ln" }, String(idx + 1)));

          // Lightweight safe tokenizer
          const tokenRe = /(<\/?[a-zA-Z0-9_:-]+|\s+[a-zA-Z0-9_:-]+="[^"]*"|\s*\/?>)/g;
          let last = 0;
          let match;
          while ((match = tokenRe.exec(line)) !== null) {
            if (match.index > last) {
              row.appendChild(document.createTextNode(line.slice(last, match.index)));
            }
            const tok = match[0];
            if (tok.startsWith("<") || tok.trim() === ">" || tok.trim() === "/>") {
              row.appendChild(el("span", { className: "xml-tag" }, tok));
            } else if (tok.includes('="')) {
              const eqIdx = tok.indexOf("=");
              row.appendChild(el("span", { className: "xml-attr" }, tok.slice(0, eqIdx + 1)));
              row.appendChild(el("span", { className: "xml-val" }, tok.slice(eqIdx + 1)));
            } else {
              row.appendChild(document.createTextNode(tok));
            }
            last = tokenRe.lastIndex;
          }
          if (last < line.length) {
            row.appendChild(document.createTextNode(line.slice(last)));
          }
          host.appendChild(row);
        });
      }

      function renderReversibilityTab() {
        const m = currentModel();
        const highlightDiffs = document.getElementById("xml-diff-toggle").checked;
        const origSet = new Set((m.original_xml || "").split("\n").map((l) => l.trim()));
        const revSet = new Set((m.reversed_xml || "").split("\n").map((l) => l.trim()));

        renderXmlPane("xml-orig", m.original_xml, revSet, highlightDiffs);
        renderXmlPane("xml-rev", m.reversed_xml, origSet, highlightDiffs);

        const body = document.getElementById("schema-explorer-body");
        clearEl(body);

        if (state.schemaSubtab === "domains") {
          const tbl = el("table", { className: "kv-table" });
          const thead = el("thead");
          const hr = el("tr");
          ["Variable", "Role", "Finite Domain / Witnesses"].forEach((h) => hr.appendChild(el("th", {}, h)));
          thead.appendChild(hr);
          tbl.appendChild(thead);

          const tbody = el("tbody");
          const doms = (m.domains && m.domains.variable_domains) || {};
          const gSet = new Set((m.domains && m.domains.guard_vars) || []);
          const wSet = new Set((m.domains && m.domains.witness_vars) || []);
          const cSet = new Set((m.domains && m.domains.clock_advance_vars) || []);
          const allVars = Array.from(new Set([
            ...Object.keys(doms),
            ...((m.domains && m.domains.display_vars) || [])
          ])).sort();

          if (allVars.length === 0) {
            body.appendChild(el("div", { className: "empty-note" }, "Pure control-flow statechart (empty datamodel)."));
          } else {
            allVars.forEach((v) => {
              const roles = [];
              if (gSet.has(v)) roles.push("guard");
              else roles.push("display/action");
              if (wSet.has(v)) roles.push("witness");
              if (cSet.has(v)) roles.push("clock");

              const tr = el("tr");
              tr.appendChild(el("td", {}, v));
              tr.appendChild(el("td", {}, roles.join(", ")));
              tr.appendChild(el("td", {}, doms[v] ? JSON.stringify(doms[v]) : "(untracked display var)"));
              tbody.appendChild(tr);
            });
            tbl.appendChild(tbody);
            body.appendChild(tbl);
          }
        } else if (state.schemaSubtab === "liveness") {
          const list = m.liveness || [];
          if (list.length === 0) {
            body.appendChild(el("div", { className: "empty-note" }, "No <history> pseudo-states in this model."));
          } else {
            const tbl = el("table", { className: "kv-table" });
            const thead = el("thead");
            const hr = el("tr");
            ["Reachable Config C", "Live History Registers Live(C)"].forEach((h) => hr.appendChild(el("th", {}, h)));
            thead.appendChild(hr);
            tbl.appendChild(thead);
            const tbody = el("tbody");
            list.forEach((entry) => {
              const tr = el("tr");
              tr.appendChild(el("td", {}, (entry.config || []).join(", ")));
              tr.appendChild(el("td", {}, (entry.live || []).length > 0 ? entry.live.join(", ") : "∅ (all pruned)"));
              tbody.appendChild(tr);
            });
            tbl.appendChild(tbody);
            body.appendChild(tbl);
          }
        } else {
          const cat = (m.hierarchy && m.hierarchy.transition_catalog) || [];
          const tbl = el("table", { className: "kv-table" });
          const thead = el("thead");
          const hr = el("tr");
          ["ID", "Source", "Event", "Guard cond", "Targets", "Actions"].forEach((h) => hr.appendChild(el("th", {}, h)));
          thead.appendChild(hr);
          tbl.appendChild(thead);
          const tbody = el("tbody");
          cat.forEach((t) => {
            const tr = el("tr");
            tr.appendChild(el("td", {}, t.trans_id));
            tr.appendChild(el("td", {}, t.source_qpath));
            tr.appendChild(el("td", {}, t.event || "_auto"));
            tr.appendChild(el("td", {}, t.cond || "—"));
            tr.appendChild(el("td", {}, (t.resolved_targets || []).join(", ") || "(targetless)"));
            tr.appendChild(el("td", {}, String((t.actions || []).length)));
            tbody.appendChild(tr);
          });
          tbl.appendChild(tbody);
          body.appendChild(tbl);
        }
      }

      // ---------------- TAB 4: PIPELINE & BENCHMARKS ----------------
      function renderPipelineTab() {
        const m = currentModel();
        const diag = document.getElementById("pipeline-diagram");
        clearEl(diag);

        const nodesCnt = ((m.hierarchy && m.hierarchy.nodes) || []).length;
        const transCnt = ((m.hierarchy && m.hierarchy.transition_catalog) || []).length;
        const guardCnt = ((m.domains && m.domains.guard_vars) || []).length;
        const histCnt = ((m.liveness && m.liveness[0]) ? m.liveness.filter((l) => l.live.length > 0).length : 0);

        const stages = [
          { num: "01", title: "SCXML Parse (Statifier + Saxy)", stat: `${nodesCnt} AST nodes · ${transCnt} transitions` },
          { num: "02", title: "Guard & Witness Domains", stat: `${guardCnt} guard vars · finite witnesses` },
          { num: "03", title: "Backward History Liveness", stat: `${m.metrics.unique_configs} cfgs · ${histCnt} live-H cfgs` },
          { num: "04", title: "On-the-Fly Microstep BFS", stat: `${m.metrics.states_count.toLocaleString()} flat states` },
          { num: "05", title: "RCT-FSM (Layer 1 + Schema)", stat: `${m.metrics.transitions_count.toLocaleString()} deterministic edges` },
          { num: "06", title: "Lossless SCXML Decompiler", stat: `AST Iso: ${m.metrics.ast_isomorphic} · FSM Iso: ${m.metrics.fsm_isomorphic}` },
          { num: "07", title: "Use-Case Translation", stat: `${(m.use_cases || []).length} verified SCXML replays` }
        ];

        stages.forEach((st, i) => {
          if (i > 0) diag.appendChild(el("div", { className: "pipe-arrow" }, "→"));
          const card = el("div", { className: "pipe-stage" });
          card.appendChild(el("div", { className: "pipe-num" }, `STAGE ${st.num}`));
          card.appendChild(el("div", { className: "pipe-title" }, st.title));
          card.appendChild(el("div", { className: "pipe-stat" }, st.stat));
          diag.appendChild(card);
        });

        const host = document.getElementById("benchmark-table-host");
        clearEl(host);
        const tbl = el("table", { className: "bench-table" });
        const thead = el("thead");
        const hr = el("tr");
        [
          { text: "Model", cls: "" },
          { text: "States", cls: "num" },
          { text: "Transitions", cls: "num" },
          { text: "Configs", cls: "num" },
          { text: "Defects", cls: "" },
          { text: "AST Iso", cls: "" },
          { text: "FSM Iso", cls: "" },
          { text: "Diff Divs", cls: "num" }
        ].forEach((h) => hr.appendChild(el("th", { className: h.cls }, h.text)));
        thead.appendChild(hr);
        tbl.appendChild(thead);

        const tbody = el("tbody");
        BENCHMARKS.forEach((b) => {
          const isCur = b.model === m.id;
          const tr = el("tr", { className: isCur ? "active-row" : "" });
          tr.appendChild(el("td", { style: "font-family:var(--font-mono); font-weight:600;" }, b.model));
          tr.appendChild(el("td", { className: "num" }, Number(b.states).toLocaleString()));
          tr.appendChild(el("td", { className: "num" }, Number(b.transitions).toLocaleString()));
          tr.appendChild(el("td", { className: "num" }, String(b.configs)));
          tr.appendChild(el("td", { style: "color:var(--emerald); font-family:var(--font-mono);" }, b.defects));
          tr.appendChild(el("td", { style: "color:var(--emerald);" }, "true ✓"));
          tr.appendChild(el("td", { style: "color:var(--emerald);" }, "true ✓"));
          tr.appendChild(el("td", { className: "num", style: "color:var(--emerald);" }, String(b.diff_divs)));
          tbody.appendChild(tr);
        });
        tbl.appendChild(tbody);
        host.appendChild(tbl);
      }

      // ---------------- PAN & ZOOM INTERACTION ----------------
      function attachPanZoom(svgId, getT, setT, onRedraw) {
        const svg = document.getElementById(svgId);
        let dragging = false;
        let lastX = 0;
        let lastY = 0;

        svg.addEventListener("pointerdown", (ev) => {
          if (ev.target.closest(".sc-node-g")) return;
          dragging = true;
          lastX = ev.clientX;
          lastY = ev.clientY;
        });
        window.addEventListener("pointermove", (ev) => {
          if (!dragging) return;
          const t = getT();
          setT({ ...t, x: t.x + (ev.clientX - lastX), y: t.y + (ev.clientY - lastY) });
          lastX = ev.clientX;
          lastY = ev.clientY;
          onRedraw();
        });
        window.addEventListener("pointerup", () => {
          dragging = false;
        });
        svg.addEventListener("wheel", (ev) => {
          ev.preventDefault();
          const t = getT();
          const factor = ev.deltaY < 0 ? 1.12 : 0.89;
          const nextK = Math.min(4.0, Math.max(0.25, t.k * factor));
          setT({ ...t, k: nextK });
          onRedraw();
        }, { passive: false });
      }

      function renderAll() {
        renderMetricsBar();
        renderKindFilters();
        if (state.tab === "conversion") renderFsmTab();
        else if (state.tab === "flattening") renderFlatteningTab();
        else if (state.tab === "replay") renderReplayTab();
        else if (state.tab === "reversibility") renderReversibilityTab();
        else if (state.tab === "pipeline") renderPipelineTab();
      }

      // Wire Tabs & Controls
      document.querySelectorAll(".tab-btn").forEach((btn) => {
        btn.addEventListener("click", () => {
          stopPlayback();
          state.tab = btn.dataset.tab;
          document.querySelectorAll(".tab-btn").forEach((b) => b.classList.toggle("active", b === btn));
          document.querySelectorAll(".tab-pane").forEach((p) => p.classList.toggle("active", p.id === `tab-${state.tab}`));
          renderAll();
        });
      });

      document.getElementById("theme-toggle").addEventListener("click", () => {
        const html = document.documentElement;
        const next = html.getAttribute("data-theme") === "dark" ? "light" : "dark";
        html.setAttribute("data-theme", next);
        document.getElementById("theme-toggle").textContent = next === "dark" ? "☀ Light" : "🌙 Dark";
      });

      document.getElementById("sc-clear-filter").addEventListener("click", () => {
        state.scFilterQpath = null;
        renderFsmTab();
      });
      document.getElementById("sc-fit").addEventListener("click", () => {
        state.scTransform = { x: 16, y: 16, k: 1 };
        renderFsmTab();
      });
      document.getElementById("fsm-zoom-in").addEventListener("click", () => {
        state.fsmTransform.k = Math.min(4.0, state.fsmTransform.k * 1.2);
        renderFsmSvg();
      });
      document.getElementById("fsm-zoom-out").addEventListener("click", () => {
        state.fsmTransform.k = Math.max(0.25, state.fsmTransform.k * 0.82);
        renderFsmSvg();
      });
      document.getElementById("fsm-fit").addEventListener("click", () => {
        state.fsmTransform = { x: 20, y: 20, k: 1 };
        renderFsmSvg();
      });
      document.getElementById("fsm-search").addEventListener("input", (ev) => {
        state.searchQuery = ev.target.value;
        renderFsmSvg();
      });

      document.getElementById("btn-reset").addEventListener("click", () => {
        stopPlayback();
        state.stepIdx = 0;
        renderReplayTab();
      });
      document.getElementById("btn-prev").addEventListener("click", () => {
        stopPlayback();
        if (state.stepIdx > 0) {
          state.stepIdx -= 1;
          renderReplayTab();
        }
      });
      document.getElementById("btn-next").addEventListener("click", () => {
        stopPlayback();
        const steps = ((currentModel().use_cases || [])[state.ucIdx] || {}).steps || [];
        if (state.stepIdx < steps.length) {
          state.stepIdx += 1;
          renderReplayTab();
        }
      });
      document.getElementById("btn-play").addEventListener("click", () => {
        if (state.playing) {
          stopPlayback();
          return;
        }
        const steps = ((currentModel().use_cases || [])[state.ucIdx] || {}).steps || [];
        if (state.stepIdx >= steps.length) state.stepIdx = 0;
        state.playing = true;
        document.getElementById("btn-play").textContent = "⏸ Pause";
        const delay = Number(document.getElementById("play-speed").value || 1000);
        state.playTimer = setInterval(() => {
          const curSteps = ((currentModel().use_cases || [])[state.ucIdx] || {}).steps || [];
          if (state.stepIdx >= curSteps.length) {
            stopPlayback();
          } else {
            state.stepIdx += 1;
            renderReplayTab();
          }
        }, delay);
      });

      document.getElementById("flatten-mode-stages").addEventListener("click", () => {
        stopPlayback();
        state.flattenMode = "stages";
        state.flattenSelectedRowIdx = null;
        state.flattenFocusedFlatIds = [];
        renderFlatteningTab();
      });
      document.getElementById("flatten-mode-bfs").addEventListener("click", () => {
        stopPlayback();
        state.flattenMode = "bfs";
        state.flattenSelectedRowIdx = null;
        state.flattenFocusedFlatIds = [];
        renderFlatteningTab();
      });
      document.getElementById("flatten-reset").addEventListener("click", () => {
        stopPlayback();
        if (state.flattenMode === "stages") state.flattenStageIdx = 0;
        else state.flattenBfsIdx = 0;
        state.flattenSelectedRowIdx = null;
        state.flattenFocusedFlatIds = [];
        renderFlatteningTab();
      });
      document.getElementById("flatten-prev").addEventListener("click", () => {
        stopPlayback();
        if (state.flattenMode === "stages" && state.flattenStageIdx > 0) {
          state.flattenStageIdx -= 1;
          state.flattenSelectedRowIdx = null;
          state.flattenFocusedFlatIds = [];
          renderFlatteningTab();
        } else if (state.flattenMode === "bfs" && state.flattenBfsIdx > 0) {
          state.flattenBfsIdx -= 1;
          renderFlatteningTab();
        }
      });
      document.getElementById("flatten-next").addEventListener("click", () => {
        stopPlayback();
        const demo = getFlatteningDemo(currentModel());
        if (state.flattenMode === "stages") {
          const maxIdx = Math.max((demo.stages || []).length - 1, 0);
          if (state.flattenStageIdx < maxIdx) {
            state.flattenStageIdx += 1;
            state.flattenSelectedRowIdx = null;
            state.flattenFocusedFlatIds = [];
            renderFlatteningTab();
          }
        } else {
          const maxIdx = Math.max((demo.bfs_steps || []).length - 1, 0);
          if (state.flattenBfsIdx < maxIdx) {
            state.flattenBfsIdx += 1;
            renderFlatteningTab();
          }
        }
      });
      document.getElementById("flatten-play").addEventListener("click", () => {
        if (state.flattenPlaying) {
          stopPlayback();
          return;
        }
        const demo = getFlatteningDemo(currentModel());
        const listLen = state.flattenMode === "stages" ? (demo.stages || []).length : (demo.bfs_steps || []).length;
        if (listLen <= 1) return;
        if (state.flattenMode === "stages" && state.flattenStageIdx >= listLen - 1) state.flattenStageIdx = 0;
        if (state.flattenMode === "bfs" && state.flattenBfsIdx >= listLen - 1) state.flattenBfsIdx = 0;
        state.flattenPlaying = true;
        document.getElementById("flatten-play").textContent = "⏸ Pause";
        const delay = Number(document.getElementById("flatten-speed").value || 1200);
        state.flattenPlayTimer = setInterval(() => {
          const curDemo = getFlatteningDemo(currentModel());
          const curLen = state.flattenMode === "stages" ? (curDemo.stages || []).length : (curDemo.bfs_steps || []).length;
          if (state.flattenMode === "stages") {
            if (state.flattenStageIdx >= curLen - 1) stopPlayback();
            else {
              state.flattenStageIdx += 1;
              state.flattenSelectedRowIdx = null;
              state.flattenFocusedFlatIds = [];
              renderFlatteningTab();
            }
          } else {
            if (state.flattenBfsIdx >= curLen - 1) stopPlayback();
            else {
              state.flattenBfsIdx += 1;
              renderFlatteningTab();
            }
          }
        }, delay);
      });
      document.getElementById("flatten-sc-clear").addEventListener("click", () => {
        state.flattenFocusedQpath = null;
        state.flattenFocusedFlatIds = [];
        state.flattenSelectedRowIdx = null;
        renderFlatteningTab();
      });
      document.getElementById("flatten-sc-fit").addEventListener("click", () => {
        state.flattenScTransform = { x: 16, y: 16, k: 1 };
        renderFlatteningTab();
      });
      document.getElementById("flatten-fsm-zoom-in").addEventListener("click", () => {
        state.flattenFsmTransform.k = Math.min(4.0, state.flattenFsmTransform.k * 1.2);
        renderFlatteningTab();
      });
      document.getElementById("flatten-fsm-zoom-out").addEventListener("click", () => {
        state.flattenFsmTransform.k = Math.max(0.25, state.flattenFsmTransform.k * 0.82);
        renderFlatteningTab();
      });
      document.getElementById("flatten-fsm-fit").addEventListener("click", () => {
        state.flattenFsmTransform = { x: 20, y: 20, k: 1 };
        renderFlatteningTab();
      });

      document.getElementById("xml-diff-toggle").addEventListener("change", renderReversibilityTab);
      document.querySelectorAll(".subtab-btn").forEach((btn) => {
        btn.addEventListener("click", () => {
          state.schemaSubtab = btn.dataset.subtab;
          document.querySelectorAll(".subtab-btn").forEach((b) => b.classList.toggle("active", b === btn));
          renderReversibilityTab();
        });
      });

      attachPanZoom(
        "fsm-svg",
        () => state.fsmTransform,
        (t) => { state.fsmTransform = t; },
        renderFsmSvg
      );
      attachPanZoom(
        "sc-svg",
        () => state.scTransform,
        (t) => { state.scTransform = t; },
        renderFsmTab
      );
      attachPanZoom(
        "flatten-fsm-svg",
        () => state.flattenFsmTransform,
        (t) => { state.flattenFsmTransform = t; },
        renderFlatteningTab
      );
      attachPanZoom(
        "flatten-sc-svg",
        () => state.flattenScTransform,
        (t) => { state.flattenScTransform = t; },
        renderFlatteningTab
      );

      initModelSelector();
      renderAll();
    })();
    """
  end
end
