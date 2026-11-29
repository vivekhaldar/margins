(async () => {
const api = window.margins, doc = document.querySelector('#doc');
let passes = 0;
const assert = (value, message) => { if (!value) throw new Error(message + ': ' + doc.innerHTML); passes++; };
const caret = (node, offset = node.childNodes.length) => {
  doc.focus(); getSelection().setPosition(node, offset);
};
const type = text => {
  for (const character of text) {
    doc.dispatchEvent(new InputEvent('beforeinput', {bubbles:true, inputType:'insertText', data:character}));
    document.execCommand('insertText', false, character);
  }
};
const text = () => doc.textContent.replace(/\u00a0/g, ' ');
api.load(''); caret(doc);
type('Hello world');
assert(doc.children.length === 1 && doc.firstElementChild.tagName === 'P' && text() === 'Hello world', 'Blank document keeps typed characters in one paragraph');
assert(doc.querySelector('p').contains(getSelection().anchorNode), 'Caret remains in the typed paragraph');
const id = api.getBlocks().blocks[0].id;
api.flushForSave(); type('!');
assert(text() === 'Hello world!' && api.getBlocks().blocks[0].id === id, 'Save and context capture preserve caret and block identity');
document.execCommand('insertParagraph'); type('Second line');
assert(doc.children.length === 2 && doc.lastElementChild.textContent === 'Second line', 'Return starts one new paragraph');
document.execCommand('selectAll'); document.execCommand('delete'); type('Fresh start');
assert(doc.children.length === 1 && text() === 'Fresh start', 'Typing works after deleting all content');
const snapshot = api.snapshot(); api.load(snapshot.html, snapshot.annotations);
caret(doc.lastElementChild); type(' again');
assert(doc.children.length === 1 && text() === 'Fresh start again', 'Typing continues after save and reload');
const state = window.MarginsAnnotations.getState();
assert(state.text.replace(/\u00a0/g, ' ') === text() && state.spans.length > 0 && state.spans.every(span => span.origin === 'author'), 'Typing retains author attribution');
api.load(''); caret(doc); type('  Leading spaces');
assert(doc.children.length === 1 && text() === '  Leading spaces', 'Leading spaces survive blank-document normalization');
api.load('<p><br></p>'); caret(doc.firstElementChild, 0); type('Empty paragraph');
assert(doc.children.length === 1 && text() === 'Empty paragraph', 'Typing works in an existing empty paragraph');
api.load(''); doc.innerHTML = '<div>Keep <em>this</em> text</div>';
const emText = doc.querySelector('em').firstChild;
getSelection().setBaseAndExtent(emText, 4, emText, 1);
api.getBlocks();
assert(doc.firstElementChild.tagName === 'P' && getSelection().anchorNode === emText && getSelection().anchorOffset === 4 && getSelection().focusOffset === 1, 'DIV conversion retains inline nodes and backward selection');
return `${passes} editor typing checks passed`;
})();
