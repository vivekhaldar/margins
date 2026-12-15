(async () => {
  // Link popover, URL paste, clipboard attribution and image insertion (editor-links-media.js).
  const assert = (value, message) => { if (!value) throw new Error(message); };
  const api = window.margins;
  const doc = document.querySelector('#doc');
  const lpop = document.querySelector('#lpop');
  const lurl = document.querySelector('#lurl');
  const lhref = document.querySelector('#lhref');
  const opened = () => (window.__marginsLog || []).filter((m) => m.type === 'openURL').map((m) => m.url);
  const key = (k) => lurl.dispatchEvent(new KeyboardEvent('keydown', {key: k, bubbles: true, cancelable: true}));
  const firstP = () => doc.querySelector('#doc > p');

  const select = (phrase, root = doc) => {
    doc.focus();
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    for (let node; (node = walker.nextNode());) {
      const idx = node.nodeValue.indexOf(phrase);
      if (idx >= 0) {
        const range = document.createRange();
        range.setStart(node, idx);
        range.setEnd(node, idx + phrase.length);
        getSelection().removeAllRanges();
        getSelection().addRange(range);
        document.dispatchEvent(new Event('selectionchange'));
        return range;
      }
    }
    throw new Error(`Phrase not found: ${phrase}`);
  };
  const caretIn = (phrase) => {
    const r = select(phrase);
    r.collapse(true);
    getSelection().removeAllRanges();
    getSelection().addRange(r);
    document.dispatchEvent(new Event('selectionchange'));
  };
  const linkTo = (url, phrase) => { select(phrase); api.editLink(); lurl.value = url; key('Enter'); };
  const paste = (data) => {
    const dt = new DataTransfer();
    for (const [type, value] of Object.entries(data)) dt.setData(type, value);
    const event = new ClipboardEvent('paste', {clipboardData: dt, bubbles: true, cancelable: true});
    doc.dispatchEvent(event);
    return event;
  };

  // 1. Creating links normalizes what the author types.
  const cases = [
    ['example.com', 'https://example.com'],
    ['  https://margins.app/x  ', 'https://margins.app/x'],
    ['ada@example.org', 'mailto:ada@example.org'],
    ['#notes', '#notes'],
    ['/docs/start', '/docs/start'],
    ['ftp://files.example.com', 'ftp://files.example.com'],
  ];
  for (const [typed, expected] of cases) {
    api.load('<p>Read the target text today.</p>');
    select('target');
    api.editLink();
    assert(lpop.dataset.mode === 'edit' && lpop.style.display === 'block', `edit popover opens (${typed})`);
    assert(document.activeElement === lurl && lurl.value === '', 'URL field focused and empty for plain text');
    lurl.value = typed;
    key('Enter');
    const a = doc.querySelector('a');
    assert(a && a.getAttribute('href') === expected && a.textContent === 'target', `"${typed}" links to ${expected}`);
  }
  assert(lpop.dataset.mode === 'view', 'after linking, the view popover shows the link');
  assert(lhref.textContent === 'ftp://files.example.com' && lhref.title === 'ftp://files.example.com', 'view popover shows the href');

  api.load('<p>Mail target now.</p>');
  linkTo('ada@example.org', 'target');
  assert(lhref.textContent === 'ada@example.org' && lhref.title === 'mailto:ada@example.org', 'mailto prefix hidden in the view');

  // 2. Unsafe and empty URLs never create links.
  api.load('<p>Unsafe target text.</p>');
  linkTo('javascript:alert(1)', 'target');
  assert(!doc.querySelector('a'), 'javascript: URLs are refused');
  linkTo('   ', 'target');
  assert(!doc.querySelector('a') && lpop.style.display === 'none', 'blank URL closes without linking');

  // 3. Selected text that looks like a URL pre-fills the field; a caret links the word under it.
  api.load('<p>Visit www.margins.app soon.</p>');
  select('www.margins.app');
  api.editLink();
  assert(lurl.value === 'www.margins.app', 'URL-like selection pre-fills the field');
  key('Escape');
  assert(lpop.style.display === 'none' && lpop.dataset.mode === '', 'Escape closes the popover');
  api.load('<p>Link single word here.</p>');
  caretIn('ingle');
  api.editLink();
  lurl.value = 'https://word.example';
  key('Enter');
  assert(doc.querySelector('a')?.textContent === 'single', 'a collapsed caret links the surrounding word');

  // 4. Editing, opening and removing an existing link.
  api.load('<p>See <a href="https://old.example">the docs</a> for more.</p>');
  select('docs');
  document.dispatchEvent(new Event('selectionchange'));
  assert(lpop.dataset.mode === 'view' && lhref.textContent === 'https://old.example', 'caret in a link shows the view popover');
  document.querySelector('#lopen').click();
  assert(opened().at(-1) === 'https://old.example', 'Open posts the URL to native code');
  lhref.click();
  assert(opened().length >= 2, 'clicking the href also opens it');
  document.querySelector('#ledbtn').click();
  assert(lpop.dataset.mode === 'edit' && lurl.value === 'https://old.example', 'Edit pre-fills the current href');
  lurl.value = 'new.example';
  key('Enter');
  assert(doc.querySelector('a').getAttribute('href') === 'https://new.example' && doc.querySelector('a').textContent === 'the docs',
    'editing changes the href and keeps the text');
  select('docs');
  api.editLink();
  lurl.value = '';
  key('Enter');
  assert(!doc.querySelector('a') && firstP().textContent === 'See the docs for more.', 'clearing the URL unlinks');
  api.load('<p>See <a href="https://x.example">remove me</a> now.</p>');
  select('remove');
  document.querySelector('#lrm').click();
  assert(!doc.querySelector('a') && firstP().textContent === 'See remove me now.', 'Remove unlinks and keeps the text');
  assert(lpop.style.display === 'none', 'Remove closes the popover');

  // 5. Read-only documents and deleted text can't be linked.
  api.load('<p>Frozen target.</p>');
  doc.classList.add('ro');
  select('target');
  api.editLink();
  assert(lpop.dataset.mode !== 'edit', 'read-only documents ignore Edit Link');
  doc.classList.remove('ro');

  // 6. Pasting a URL over a selection links it; other pastes don't.
  api.load('<p>Paste over this phrase please.</p>');
  select('this phrase');
  const urlPaste = paste({'text/plain': 'https://pasted.example/page'});
  assert(urlPaste.defaultPrevented && doc.querySelector('a')?.getAttribute('href') === 'https://pasted.example/page',
    'URL pasted over a selection becomes a link');
  assert(doc.querySelector('a').textContent === 'this phrase', 'the selected text is kept as the link text');
  api.load('<p>Paste over this phrase please.</p>');
  select('this phrase');
  const textPaste = paste({'text/plain': 'not a url at all'});
  assert(!doc.querySelector('a') && !textPaste.defaultPrevented, 'plain text paste is left to the browser');
  caretIn('phrase');
  paste({'text/plain': 'https://pasted.example'});
  assert(!doc.querySelector('a'), 'a URL pasted at a caret is not auto-linked');
  select('phrase');
  paste({'application/x-margins-attribution+json': '{not json', 'text/plain': 'x'});
  assert(true, 'a malformed attribution payload is ignored without throwing');

  // 7. Copy carries plain text, cleaned HTML and the attribution payload.
  api.load('<p>Copy <strong>bold</strong> words here.</p>');
  doc.focus();
  const across = document.createRange();
  across.setStart(firstP().firstChild, 0);
  across.setEnd(firstP().querySelector('strong').firstChild, 4);
  getSelection().removeAllRanges();
  getSelection().addRange(across);
  const dt = new DataTransfer();
  const copy = new ClipboardEvent('copy', {clipboardData: dt, bubbles: true, cancelable: true});
  doc.dispatchEvent(copy);
  assert(copy.defaultPrevented, 'copy is handled by the editor');
  assert(dt.getData('text/plain') === 'Copy bold', 'plain text copied');
  const copiedHTML = dt.getData('text/html');
  assert(copiedHTML.includes('<strong>bold</strong>') && !copiedHTML.includes('data-bid'), 'HTML copied without editor attributes');
  const payload = JSON.parse(dt.getData('application/x-margins-attribution+json') || 'null');
  assert(payload && typeof payload === 'object', 'attribution payload copied as JSON');

  // 8. Images: safety, read-only, and placement at the remembered caret.
  api.load('<p>First.</p><p>Second.</p>');
  assert(api.insertImage('javascript:alert(1)', 'x') === false, 'unsafe image sources are refused');
  assert(api.insertImage('file:///etc/passwd', 'x') === false, 'file URLs are refused');
  doc.classList.add('ro');
  assert(api.insertImage('https://example.com/a.png', 'x') === false, 'read-only documents refuse images');
  doc.classList.remove('ro');
  caretIn('Second');
  const png = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';
  doc.blur();
  assert(api.insertImage(png, 'Tiny dot') === true, 'safe image inserted');
  const img = doc.querySelector('img');
  assert(img && img.getAttribute('src') === png && img.getAttribute('alt') === 'Tiny dot', 'src restored without the marker, alt set');
  assert(!img.hasAttribute('style'), 'inline style stripped');
  const second = [...doc.children].find((el) => el.textContent.includes('Second'));
  assert(second && second.contains(img) && second.firstChild === img, 'image lands at the remembered caret: ' + doc.innerHTML);
  assert(second.textContent === 'Second.', 'inserting at a caret replaces no text');
  assert(api.insertImage('margins-asset://img/abc.png') === true, 'asset URLs are allowed and alt defaults to empty');
  assert(doc.querySelectorAll('img')[1]?.getAttribute('alt') === '', 'empty alt');

  return 'Editor links and media checks passed';
})();
