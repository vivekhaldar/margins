(async () => {
  // Agent-run thread rendering for the annotation card (annotations-agent-ui.js), driven with a recording helper.
  const assert = (value, message) => { if (!value) throw new Error(message); };
  const ui = window.MarginsAnnotationAgentUI;
  assert(ui && ui.threadStatus && ui.renderListItem && ui.renderThread, 'agent UI module is loaded by editor.html');

  // ---- threadStatus ----
  const status = (messages) => ui.threadStatus({messages});
  assert(status([]).label === 'Done' && !status([]).working, 'empty thread is done');
  assert(ui.threadStatus(null).label === 'Done', 'missing thread is tolerated');
  assert(status([{status: 'done'}, {status: 'working'}]).label === 'Working', 'any working message wins');
  assert(status([{status: 'working'}, {status: 'failed'}]).label === 'Working', 'working beats a failed last message');
  assert(status([{status: 'done'}, {status: 'failed'}]).label === 'Failed', 'failed last message');
  assert(status([{status: 'failed'}, {status: 'done'}]).label === 'Done', 'an earlier failure does not stick');
  assert(status([{status: 'pending', changes: 2}]).label === 'Pending review', 'pending with changes');
  assert(status([{status: 'pending', changes: 0}]).label === 'Done', 'pending without changes is done');
  assert(status([{status: 'reviewed'}, {status: 'done'}]).label === 'Reviewed', 'reviewed');
  assert(status([{status: 'pending', changes: 1}, {status: 'reviewed'}]).label === 'Pending review', 'pending beats reviewed');
  assert(status([{cloud: true}]).cloud && status([{cloudTask: {}}]).cloud && !status([{}]).cloud, 'cloud detection');
  assert(status([{text: 'a'}, {text: 'b'}]).last.text === 'b', 'last message exposed');

  // ---- recording helper and MarginsAgentThreads stub ----
  const calls = [];
  const savedThreads = window.MarginsAgentThreads;
  const savedMargins = window.margins.revealStep;
  let anchored = true;
  window.MarginsAgentThreads = {
    openURL: (url) => calls.push(['openURL', url]),
    stopStep: (step) => calls.push(['stop', step]),
    hasAnchor: () => anchored,
    openThread: (id) => calls.push(['openThread', id]),
    sendToThread: (id, body) => calls.push(['send', id, body]),
  };
  window.margins.revealStep = (step) => calls.push(['reveal', step]);
  const helper = (readOnly = false) => {
    const content = document.createElement('div');
    const h = {
      content, readOnly, forms: [],
      node(tag, cls, text) { const el = document.createElement(tag); if (cls) el.className = cls; if (text != null) el.textContent = text; return el; },
      button(label, onClick, cls) { const b = document.createElement('button'); b.textContent = label; if (cls) b.className = cls; b.onclick = onClick; return b; },
      shorten: (t) => (t.length > 20 ? t.slice(0, 19) + '…' : t),
      date: (d) => (d ? `D(${d})` : ''),
      showAgentThread: (id) => calls.push(['show', id]),
      paragraph: (t) => content.append(h.node('p', 'para', t)),
      quote: (t) => content.append(h.node('blockquote', '', t)),
      close: (focus) => calls.push(['close', focus]),
      formEditor: (opts) => h.forms.push(opts),
      renderCard: () => calls.push(['renderCard']),
      announce: (t) => calls.push(['announce', t]),
    };
    return h;
  };
  const buttons = (root) => [...root.querySelectorAll('button')];
  const byText = (root, text) => buttons(root).find((b) => b.textContent === text);

  try {
    // ---- renderListItem ----
    const listThread = {id: 't1', updatedAt: '2026-05-01', createdAt: '2026-04-01', messages: [
      {text: 'Summarise the whole design document please', provider: 'Codex', status: 'done'},
      {text: 'And shorter', provider: 'Claude', status: 'working', cloud: true},
    ]};
    const item = ui.renderListItem(listThread, helper());
    const spans = [...item.querySelectorAll('span')];
    assert(item.className === 'annotation-list-item', 'list item class');
    assert(spans[0].textContent === 'Agent (Cloud) · Working' && spans[0].classList.contains('is-working'), 'status label');
    assert(spans[1].textContent === 'Summarise the whole…', 'first prompt shortened');
    assert(spans[2].textContent === 'Claude · 2 turns · D(2026-05-01)', 'detail: latest provider, turns, updated date');
    item.click();
    assert(calls.at(-1)[0] === 'show' && calls.at(-1)[1] === 't1', 'clicking opens the thread');
    const bare = ui.renderListItem({id: 't2', messages: [{summary: 'Only summary'}]}, helper());
    assert(bare.querySelectorAll('span')[1].textContent === 'Only summary', 'summary stands in for missing text');
    assert(bare.querySelectorAll('span').length === 2, 'no detail line when nothing is known');
    const empty = ui.renderListItem({id: 't3'}, helper());
    assert(empty.textContent.includes('Agent run'), 'fallback title for an empty thread');

    // ---- renderThread: missing, finished, failed, working ----
    let h = helper();
    ui.renderThread(null, h);
    assert(h.content.textContent === 'This agent thread is no longer available.', 'missing thread message');

    h = helper();
    const finished = {id: 'f1', quote: '  selected words ', createdAt: '2026-01-01', messages: [
      {text: 'Tighten', createdAt: 'c1', provider: 'Codex', status: 'pending', changes: 2, step: 3, reply: 'Done it.',
        summary: 'Tightened intro', notes: ['note one', ''], files: ['a.md', 'b.md'],
        steps: [{id: 's1', title: 'Read file', status: 'done', detail: 'a.md'}, {kind: 'execute'}],
        cloudTask: {backend: 'Copilot', repo: 'o/r', baseRef: 'main', cloudState: 'completed', htmlURL: 'https://task', pullRequestURL: ' '}},
      {text: 'Thanks', provider: 'Codex', status: 'done', files: []},
    ]};
    ui.renderThread(finished, h);
    const text = h.content.textContent;
    assert(h.content.querySelector('.annotation-badge').textContent === 'Pending review', 'thread badge');
    assert(h.content.querySelector('blockquote')?.textContent.includes('selected words'), 'quote shown');
    assert(text.includes('Done it.') && text.includes('Tightened intro'), 'reply and differing summary shown');
    assert(text.includes('note one') && h.content.querySelectorAll('.annotation-hint').length >= 3, 'non-empty notes shown');
    assert(text.includes('Changed files: a.md, b.md'), 'changed files listed');
    assert(text.includes('No changes needed.'), 'a reply-less run with no files says so');
    assert(text.includes('Copilot · o/r · main · completed'), 'cloud task metadata');
    byText(h.content, 'Review 2 changes ↓').click();
    assert(calls.at(-1)[0] === 'reveal' && calls.at(-1)[1] === 3, 'review button reveals the step');
    byText(h.content, 'Open task ↗').click();
    assert(calls.at(-1)[1] === 'https://task', 'task link opens');
    assert(!byText(h.content, 'Open PR ↗'), 'blank PR URL has no button');
    const tools = [...h.content.querySelectorAll('details.annotation-tool')];
    assert(tools.length === 2 && tools[0].dataset.stepId === 's1' && tools[1].dataset.stepId === '1', 'tool steps keyed by id or index');
    assert(tools[0].querySelector('pre')?.textContent === 'a.md' && !tools[1].querySelector('pre'), 'details only when present');
    assert(tools[1].querySelector('.annotation-tool-title').textContent === 'execute', 'kind stands in for a missing title');
    byText(h.content, 'Open in margin thread').click();
    assert(calls.at(-2)[0] === 'close' && calls.at(-1)[0] === 'openThread' && calls.at(-1)[1] === 'f1', 'open in margin thread');
    assert(h.forms.length === 1 && h.forms[0].save === 'Send', 'follow-up form offered when idle');
    h.forms[0].submit('More please');
    assert(calls.some((c) => c[0] === 'send' && c[1] === 'f1' && c[2] === 'More please'), 'follow-up sent to the thread');
    assert(calls.some((c) => c[0] === 'announce' && c[1] === 'Sent to agent.'), 'follow-up announced');

    h = helper();
    ui.renderThread({id: 'x', messages: [{text: 'Go', status: 'failed', error: ''}]}, h);
    assert(h.content.textContent.includes('Something went wrong.'), 'failure fallback message');
    assert(h.content.querySelector('.annotation-badge').textContent === 'Failed', 'failed badge');

    h = helper();
    ui.renderThread({id: 'w', messages: [{text: 'Go', status: 'working', step: 9, activity: 'Reading…'}]}, h);
    assert(h.content.textContent.includes('Reading…'), 'live activity shown');
    byText(h.content, 'Stop').click();
    assert(calls.at(-1)[0] === 'stop' && calls.at(-1)[1] === 9, 'Stop stops the step');
    assert(h.forms.length === 0, 'no follow-up while working');

    h = helper();
    ui.renderThread({id: 'p', messages: [{text: 'Go', status: 'working', step: 2, waiting: true}]}, h);
    assert(h.content.textContent.includes('Waiting for permission'), 'waiting for permission');
    h = helper();
    ui.renderThread({id: 'c', messages: [{text: 'Go', status: 'working', step: 2, cloud: true, cloudTask: {backend: 'Copilot'}}]}, h);
    assert(!byText(h.content, 'Stop'), 'Copilot cloud runs cannot be stopped from here');
    h = helper();
    ui.renderThread({id: 'a', messages: [{text: 'Go', status: 'working', step: 2, cloud: true, cloudTask: {backend: 'Amp'}}]}, h);
    assert(byText(h.content, 'Stop'), 'Amp cloud runs can be stopped');

    // Read-only and unanchored threads offer no actions.
    anchored = false;
    h = helper(true);
    ui.renderThread({id: 'r', messages: [{text: 'Go', status: 'done', reply: 'ok'}]}, h);
    assert(!byText(h.content, 'Open in margin thread') && h.forms.length === 0, 'read-only threads have no actions');
    h = helper();
    ui.renderThread({id: 'u', messages: [{text: 'Go', status: 'done', reply: 'ok'}]}, h);
    assert(!byText(h.content, 'Open in margin thread') && h.forms.length === 1, 'unanchored threads can still be followed up');
  } finally {
    window.MarginsAgentThreads = savedThreads;
    window.margins.revealStep = savedMargins;
  }

  return 'Editor agent UI checks passed';
})();
