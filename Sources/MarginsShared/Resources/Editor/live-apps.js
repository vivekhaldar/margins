// Live apps: interactive <figure data-app> blocks that run inside the document page.
// The app's source is canonical. The editor parks it in data-app-src, renders it live
// (trusted documents) or as inert source (untrusted, history, deleted side of a change),
// and always saves the source, never the app's live DOM.
(() => {
  'use strict';
  const APP = 'figure[data-app]';
  const SRC = 'data-app-src';
  const CLIP = 'application/x-margins-app+html';
  // Events from inside an app stop at its container so the editor never sees app
  // typing, slider drags or key presses as author edits or review shortcuts.
  const ISOLATED = ['beforeinput', 'input', 'change', 'keydown', 'keyup', 'keypress', 'paste', 'cut', 'drop',
    'compositionstart', 'compositionend', 'dragstart'];
  const doc = document.getElementById('doc');
  const mounted = new WeakMap();
  const isolated = new WeakSet();
  const inertDoc = document.implementation.createHTMLDocument('');
  let trusted = false;
  let hooks = {};

  const elementOf = node => (node?.nodeType === 1 ? node : node?.parentElement) || null;
  const appOf = node => elementOf(node)?.closest?.(APP) || null;
  const appsIn = root => (root ? [...(root.matches?.(APP) ? [root] : []), ...(root.querySelectorAll?.(APP) || [])] : []);
  const sourceOf = el => (el.hasAttribute(SRC) ? el.getAttribute(SRC) : el.innerHTML.trim());
  // Strictly inside an app (not the container itself): kept verbatim when trusted.
  const insideApp = node => !!elementOf(node)?.parentElement?.closest?.(APP);
  const keeps = node => trusted && insideApp(node);

  function park(el) {
    el.setAttribute(SRC, sourceOf(el));
    el.replaceChildren();
  }

  // Parse into an inert fragment. App markup waits in data-app-src, so nothing in it
  // (not even an <img onerror>) runs until mount() decides the app may be live.
  function fragment(html) {
    const template = document.createElement('template');
    template.innerHTML = html || '';
    appsIn(template.content).forEach(park);
    return template.content;
  }
  const setHTML = (el, html) => el.replaceChildren(fragment(html));

  // Rebuild each app's source inside a copy. Copies live in a document with no
  // browsing context, so restoring markup there never loads images or runs handlers.
  function serialize(root) {
    appsIn(root).forEach(el => {
      if (!el.hasAttribute(SRC)) return;
      const source = el.getAttribute(SRC);
      el.innerHTML = source;
      // Apps may decorate their container at runtime; only its identity is document state.
      [...el.attributes].forEach(a => { if (!['data-app', 'data-bid'].includes(a.name)) el.removeAttribute(a.name); });
    });
    return root;
  }
  const inertClone = el => serialize(inertDoc.importNode(el, true));
  const outerHTML = el => inertClone(el).outerHTML;

  function runScripts(el) {
    el.querySelectorAll('script').forEach(old => {
      const script = document.createElementNS(old.namespaceURI, 'script');
      [...old.attributes].forEach(a => script.setAttribute(a.name, a.value));
      script.textContent = old.textContent;
      old.replaceWith(script);
    });
  }

  function inertView(source) {
    const wrap = document.createElement('div');
    wrap.className = 'app-inert';
    const label = document.createElement('div');
    label.className = 'app-label';
    label.textContent = trusted ? 'Live app · source (not running here)' : 'Live app · paused: this document is not trusted to run scripts';
    const pre = document.createElement('pre');
    pre.textContent = source;
    wrap.append(label, pre);
    return wrap;
  }

  const liveAllowed = el => trusted && !doc.classList.contains('ro') && !el.closest('del,.diff-removed');

  // Run-once: an element keeps its running instance until its source or liveness changes.
  function mount(el) {
    if (!isolated.has(el)) {
      isolated.add(el);
      ISOLATED.forEach(type => el.addEventListener(type, e => e.stopPropagation()));
    }
    const src = sourceOf(el), live = liveAllowed(el), previous = mounted.get(el);
    if (previous && previous.src === src && previous.live === live) return;
    mounted.set(el, {src, live});
    el.setAttribute(SRC, src);
    el.contentEditable = 'false';
    if (!live) { el.replaceChildren(inertView(src)); return; }
    el.innerHTML = src;
    runScripts(el);
  }
  const mountAll = () => appsIn(doc).forEach(mount);

  // True when every record is app activity (canvas redraws, slider attributes, mounts).
  const internal = records => records.length > 0 && records.every(r => r.target !== doc && !!appOf(r.target));

  function setTrusted(on) {
    trusted = !!on;
    mountAll();
    return trusted;
  }

  function selectedApps(range) {
    return appsIn(doc).filter(el => range.intersectsNode(el));
  }

  document.addEventListener('copy', e => {
    const selection = getSelection();
    if (!e.clipboardData || !selection.rangeCount || !doc.contains(selection.anchorNode) || !hooks.selectionHTML) return;
    const range = selection.getRangeAt(0), inner = appOf(range.startContainer);
    // Text selected inside one app copies natively; selections that include apps copy their source.
    if (!selectedApps(range).length || (inner && inner === appOf(range.endContainer))) return;
    e.clipboardData.setData(CLIP, hooks.selectionHTML(range));
    e.clipboardData.setData('text/html', hooks.selectionHTML(range));
    e.clipboardData.setData('text/plain', selection.toString());
    e.preventDefault();
  }, true);

  function topBlock(node) {
    let el = elementOf(node);
    while (el && el.parentElement !== doc) el = el.parentElement;
    return el && doc.contains(el) ? el : null;
  }

  function pasteApps(html) {
    const anchor = topBlock(getSelection().anchorNode) || doc.lastElementChild;
    const nodes = hooks.blocksFrom(html);
    const ref = anchor ? anchor.nextSibling : null;
    nodes.forEach(node => doc.insertBefore(node, ref));
    hooks.normalize();
    hooks.noteEdit(nodes[0]);
  }

  window.addEventListener('paste', e => {
    if (!doc.contains(e.target) || doc.classList.contains('ro') || !e.clipboardData) return;
    const own = e.clipboardData.getData(CLIP);
    const html = e.clipboardData.getData('text/html');
    if (own && trusted && hooks.blocksFrom) {
      e.preventDefault(); e.stopImmediatePropagation();
      pasteApps(own);
    } else if (!own && /\bdata-app\b/i.test(html)) {
      // Foreign markup never becomes an app: drop the marker and let WebKit's paste sanitize the rest.
      e.preventDefault(); e.stopImmediatePropagation();
      document.execCommand('insertHTML', false, html.replace(/\sdata-app(-src)?\b(\s*=\s*("[^"]*"|'[^']*'|[^\s>]+))?/gi, ''));
    }
  }, true);

  window.MarginsLiveApps = {
    APP, SRC, appOf, appsIn, insideApp, keeps, fragment, setHTML, serialize, inertClone, outerHTML,
    mount, mountAll, internal, setTrusted,
    isTrusted: () => trusted,
    connect: (value) => { hooks = Object.assign({}, hooks, value); },
    api: {setLiveAppsTrusted: setTrusted},
  };
})();
