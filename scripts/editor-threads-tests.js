(async () => {
  const assert = (value, message) => { if (!value) throw new Error(message); };
  const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
  const api = window.margins;
  const doc = document.querySelector('#doc');
  const tpop = document.querySelector('#tpop');
  const tquote = document.querySelector('#tquote');
  const tin = document.querySelector('#tin');
  const chip = document.querySelector('#askchip');
  const lpop = document.querySelector('#lpop');
  const pop = document.querySelector('#pop');
  const askMessages = () => (window.__marginsLog || []).filter((m) => m.type === 'ask');

  const selectText = (el, phrase) => {
    doc.focus();
    const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
    for (let node; (node = walker.nextNode());) {
      const idx = node.nodeValue.indexOf(phrase);
      if (idx >= 0) {
        const range = document.createRange();
        range.setStart(node, idx);
        range.setEnd(node, idx + phrase.length);
        const sel = getSelection();
        sel.removeAllRanges();
        sel.addRange(range);
        document.dispatchEvent(new Event('selectionchange'));
        return range;
      }
    }
    throw new Error(`Phrase not found: ${phrase}`);
  };

  api.load('<h1>Intro</h1><p>First paragraph with <a href="https://example.com">a link</a> and selectable text.</p><h2>Details</h2><p>Second paragraph for context menu and chip tests.</p>');
  const blocks = api.getBlocks().blocks;
  const firstP = doc.querySelectorAll('#doc > p')[0];
  const secondP = doc.querySelectorAll('#doc > p')[1];

  // 1. Cmd-J starts a thread and closes any open link/refine popovers.
  lpop.style.display = 'block';
  pop.style.display = 'block';
  selectText(firstP, 'selectable text');
  const cmdJ = new KeyboardEvent('keydown', { key: 'j', metaKey: true, bubbles: true, cancelable: true });
  doc.dispatchEvent(cmdJ);
  assert(cmdJ.defaultPrevented, 'Cmd-J prevents default when text is selected');
  assert(tpop.style.display === 'flex', 'Cmd-J opens the selection thread popover');
  assert(lpop.style.display === 'none', 'Starting a thread hides an open link popover');
  assert(pop.style.display === 'none', 'Starting a thread hides an open refine popover');
  assert(tquote.textContent.includes('selectable text'), 'Thread popover displays the selected quote');
  assert(document.activeElement === tin, 'Thread input receives focus');

  const beforeAsk = askMessages().length;
  tin.value = 'Tighten this phrase.';
  tin.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
  assert(askMessages().length === beforeAsk + 1, 'Submitting the thread sends an ask message');
  const lastAsk = askMessages().at(-1);
  assert(lastAsk.quote === 'selectable text', 'Ask payload includes selected quote');
  assert(lastAsk.anchor === blocks[1].id, 'Ask payload includes anchor block ID');
  assert(lastAsk.message === 'Tighten this phrase.', 'Ask payload includes user message');

  // Escape closes the thread popover.
  tin.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
  assert(tpop.style.display === 'none', 'Escape closes the thread popover');

  // 2. Right-click context menu "Ask agent about selection" starts a thread.
  selectText(secondP, 'context menu');
  doc.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: 120, clientY: 160 }));
  const menu = document.querySelector('.annotation-context');
  assert(menu, 'Right-click on a selection opens the context menu');
  const askItem = [...menu.querySelectorAll('[role="menuitem"]')].find((el) => el.textContent === 'Ask agent about selection');
  assert(askItem, 'Context menu includes "Ask agent about selection"');
  askItem.click();
  assert(tpop.style.display === 'flex', 'Context menu "Ask agent about selection" opens the thread popover');
  assert(tquote.textContent.includes('context menu'), 'Context menu thread quotes the selected passage');
  document.querySelector('#tclose').click();
  assert(tpop.style.display === 'none', 'Close button dismisses the thread popover');

  // 3. Floating Ask chip starts a thread.
  selectText(secondP, 'chip tests');
  await wait(220);
  assert(chip.style.display === 'flex', 'Selecting text shows the floating Ask chip');
  chip.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }));
  assert(tpop.style.display === 'flex', 'Clicking the Ask chip opens the thread popover');
  assert(tquote.textContent.includes('chip tests'), 'Ask chip thread quotes the selected passage');
  document.querySelector('#tclose').click();

  // 4. Clicking an outline heading scrolls and flashes without ReferenceError.
  await wait(160);
  const headingLink = document.querySelector('#otoc a[data-i="1"]');
  assert(headingLink, 'Outline renders heading links');
  headingLink.click();
  const secondHeading = doc.querySelector('h2');
  assert(secondHeading.classList.contains('flash'), 'Clicking an outline heading flashes the target heading');

  // 5. Agent runs appear as a comment kind in Browse and show live activity + Stop.
  api.setThreads([{
    id: '11111111-1111-1111-1111-111111111111',
    quote: 'First paragraph',
    anchor: blocks[1].id,
    focus: [blocks[1].id],
    createdAt: '2026-12-11T00:00:00Z',
    updatedAt: '2026-12-11T00:00:00Z',
    messages: [{
      id: '22222222-2222-2222-2222-222222222222',
      step: 7,
      text: 'Summarize this section',
      provider: 'Claude',
      status: 'working',
      activity: 'Reading files…',
      cloud: false,
      changes: 0,
      notes: [],
      files: [],
      steps: [],
    }],
  }]);
  const countText = document.querySelector('#annotation-count').textContent;
  assert(countText.includes('1 running'), `Browse count should show running agent (${countText})`);
  api.showAgentRuns();
  const card = document.querySelector('#annotation-card');
  assert(!card.hidden, 'showAgentRuns opens the annotation card');
  const filter = document.querySelector('#annotation-filter');
  assert(filter && filter.value === 'agents', 'showAgentRuns selects the Agent runs filter');
  const item = document.querySelector('#annotation-items .annotation-list-item');
  assert(item && item.textContent.includes('Agent · Working'), 'Browse lists the running agent thread');
  item.click();
  assert(card.textContent.includes('Reading files…'), 'Agent thread card shows live activity');
  const stopBtn = [...card.querySelectorAll('button')].find((b) => b.textContent === 'Stop');
  assert(stopBtn, 'Working agent thread card includes a Stop button');
  stopBtn.click();
  const stopMsg = (window.__marginsLog || []).find((m) => m.type === 'stop' && m.step === 7);
  assert(stopMsg, 'Clicking Stop in agent thread card posts stop message');

  return 'Editor threads checks passed';
})();
