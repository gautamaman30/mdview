"use strict";

const article = document.getElementById("article");
const workspace = document.getElementById("workspace");
const welcome = document.getElementById("welcome");
const sidebar = document.getElementById("sidebar");
const outline = document.getElementById("outline");
const readingPane = document.getElementById("reading-pane");
const sourcePane = document.getElementById("source-pane");
const findBar = document.getElementById("find-bar");
const findInput = document.getElementById("find-input");
const findCount = document.getElementById("find-count");

let documentData;
let editor;
let mode = "preview";
let showOutline = true;
let headings = [];
let matches = [];
let currentMatch = -1;
let activeHeading;
let queuedOutlineUpdate = false;
let searchTimer;

function send(action, value) {
  window.webkit.messageHandlers.reader.postMessage({ action, value: value ?? null });
}

function escapeAttribute(text) {
  const entities = { "&": "&amp;", '"': "&quot;", "<": "&lt;", ">": "&gt;", "'": "&#39;" };
  return String(text).replace(/[&<>"']/g, character => entities[character]);
}

function targetType(target) {
  if (/[\u0000-\u001f\u007f\\]/.test(target)) return "invalid";
  if (target.startsWith("#")) return "fragment";
  if (/^https:\/\//i.test(target)) return "https";
  if (/^(http:\/\/|mailto:)/i.test(target)) return "external";
  if (target && !target.startsWith("/") && !/^[^/?#]*:/.test(target)) return "relative";
  return "invalid";
}

const parser = new marked.Marked({
  gfm: true,
  renderer: {
    html() { return ""; },
    link(token) {
      const label = this.parser.parseInline(token.tokens);
      const type = targetType(token.href);
      if (type === "invalid") return label;
      const href = type === "relative" ? "#" : token.href;
      const title = token.title ? ' title="' + escapeAttribute(token.title) + '"' : "";
      return '<a href="' + escapeAttribute(href) + '" data-target="' + escapeAttribute(token.href) +
        '"' + title + ">" + label + "</a>";
    },
    image(token) {
      const alt = this.parser.parseInline(token.tokens, this.parser.textRenderer);
      const type = targetType(token.href);
      let src;

      if (type === "https") {
        src = token.href;
      } else if (type === "relative") {
        const query = new URLSearchParams({ path: token.href });
        src = "mdimage://document/" + documentData.imageToken + "?" + query;
      } else {
        return escapeAttribute(alt);
      }

      const title = token.title ? ' title="' + escapeAttribute(token.title) + '"' : "";
      return '<img src="' + escapeAttribute(src) + '" alt="' + escapeAttribute(alt) +
        '" referrerpolicy="no-referrer"' + title + ">";
    }
  }
});

function element(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text) node.textContent = text;
  return node;
}

function addCodeControls() {
  for (const block of article.querySelectorAll("pre")) {
    const code = block.querySelector("code");
    if (!code) continue;
    const languageClass = [...code.classList].find(name => name.startsWith("language-"));
    const language = languageClass?.slice("language-".length) || "Code";
    const wrapper = element("div", "code-block");
    const toolbar = element("div", "code-toolbar");
    const copy = element("button", "", "");
    const copyLabel = element("span", "", "Copy");
    copy.type = "button";
    copy.setAttribute("aria-label", "Copy code");
    copy.append(element("span", "icon copy"), copyLabel);
    copy.addEventListener("click", () => {
      send("copy", code.textContent);
      copyLabel.textContent = "Copied";
      setTimeout(() => { copyLabel.textContent = "Copy"; }, 1400);
    });
    toolbar.append(element("span", "", language), copy);
    block.replaceWith(wrapper);
    wrapper.append(toolbar, block);
  }

  for (const table of article.querySelectorAll("table")) {
    const wrapper = element("div", "table-scroll");
    table.replaceWith(wrapper);
    wrapper.append(table);
  }
}

function headingSlug(label) {
  return label.toLowerCase().replace(/[^\p{Letter}\p{Mark}\p{Number}\s_-]/gu, "").replace(/\s/g, "-") || "section";
}

function setActiveHeading(entry) {
  if (entry === activeHeading) return;
  activeHeading?.button.removeAttribute("aria-current");
  entry?.button.setAttribute("aria-current", "location");
  activeHeading = entry;
}

function buildOutline() {
  const nodes = [...article.querySelectorAll("h1, h2, h3, h4, h5, h6")];
  const baseLevel = Math.min(...nodes.map(node => Number(node.tagName[1])));
  const used = new Set();
  const links = document.createDocumentFragment();
  headings = nodes.map(node => {
    const label = node.textContent.trim();
    const base = headingSlug(label);
    let slug = base;
    let duplicate = 1;
    while (used.has(slug)) slug = base + "-" + duplicate++;
    used.add(slug);
    node.id = "heading-" + slug;

    const button = element("button", "outline-link", label || "Untitled heading");
    button.title = label;
    button.style.setProperty("--depth", Math.min(Number(node.tagName[1]) - baseLevel, 3) * 9 + "px");
    const entry = { node, button, slug };
    button.addEventListener("click", () => goToHeading(entry));
    links.append(button);
    return entry;
  });
  outline.replaceChildren(links);
  document.getElementById("outline-empty").hidden = headings.length !== 0;
  setActiveHeading(headings[0]);
}

function goToHeading(entry) {
  setMode("preview");
  entry.node.scrollIntoView({ block: "start" });
  setActiveHeading(entry);
}

function jump(fragment) {
  const raw = fragment.replace(/^#/, "");
  let decoded;
  try { decoded = decodeURIComponent(raw); } catch { return; }
  const entry = headings.find(item => item.slug === decoded);
  if (entry) goToHeading(entry);
}

readingPane.addEventListener("scroll", () => {
  if (queuedOutlineUpdate || sidebar.hidden || !headings.length) return;
  queuedOutlineUpdate = true;
  requestAnimationFrame(() => {
    queuedOutlineUpdate = false;
    const top = readingPane.getBoundingClientRect().top + 35;
    let current = headings[0];
    for (const entry of headings) {
      if (entry.node.getBoundingClientRect().top > top) break;
      current = entry;
    }
    setActiveHeading(current);
  });
}, { passive: true });

article.addEventListener("click", event => {
  const link = event.target.closest("a[data-target]");
  if (!link) return;
  event.preventDefault();
  const target = link.dataset.target;
  if (target.startsWith("#")) {
    jump(target);
  } else {
    send("link", target);
  }
});

function showDocument(data) {
  const scrollTop = data.preservePosition ? readingPane.scrollTop : 0;
  const sourceScroll = data.preservePosition && editor ? editor.getScrollInfo().top : 0;
  clearMatches();
  documentData = data;
  welcome.hidden = true;
  workspace.hidden = false;
  for (const button of document.querySelectorAll(".toolbar button")) button.disabled = false;

  // A template keeps generated nodes inert until the Markdown renderer has finished.
  const template = document.createElement("template");
  try {
    template.innerHTML = parser.parse(data.text);
  } catch {
    template.content.append(element("p", "doc-placeholder", "This file could not be rendered. Its text is available in Source."));
  }

  article.replaceChildren(template.content);
  if (!article.firstElementChild) article.append(element("p", "doc-placeholder", "This file has no preview content."));
  addCodeControls();
  buildOutline();
  const lineCount = data.text ? data.text.split(/\r\n?|\n/).length : 0;
  document.getElementById("file-length").textContent = lineCount.toLocaleString() + (lineCount === 1 ? " line" : " lines");
  if (editor) editor.setValue(data.text);

  updateMode();
  readingPane.scrollTop = scrollTop;
  if (editor) editor.scrollTo(null, sourceScroll);
  if (data.fragment) jump(data.fragment);
  if (!findBar.hidden) updateSearch();
}

function ensureEditor() {
  if (!editor) {
    editor = CodeMirror(sourcePane, {
      value: documentData.text,
      mode: { name: "markdown", highlightFormatting: true },
      lineNumbers: true,
      lineWrapping: true,
      readOnly: true
    });
  }
  return editor;
}

function updateMode() {
  const preview = mode === "preview";
  sidebar.hidden = !preview || !showOutline;
  readingPane.hidden = !preview;
  sourcePane.hidden = preview;
  document.querySelector('[data-action="preview"]').setAttribute("aria-pressed", String(preview));
  document.querySelector('[data-action="source"]').setAttribute("aria-pressed", String(!preview));
  const outlineButton = document.querySelector('[data-action="outline"]');
  outlineButton.disabled = !preview;
  outlineButton.setAttribute("aria-pressed", String(!sidebar.hidden));
  if (!preview) ensureEditor().refresh();
}

function setMode(next) {
  if (next === mode) return;
  clearMatches();
  mode = next;
  updateMode();
  if (!findBar.hidden) updateSearch();
}

function clearMatches() {
  for (const match of matches) {
    if (match.mark) match.mark.clear();
    if (match.node) {
      const parent = match.node.parentNode;
      match.node.replaceWith(...match.node.childNodes);
      parent?.normalize();
    }
  }
  matches = [];
  currentMatch = -1;
}

function findPreviewMatches(query) {
  const escaped = query.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const pattern = new RegExp(escaped, "gi");
  const walker = document.createTreeWalker(article, NodeFilter.SHOW_TEXT, {
    acceptNode(node) {
      return node.parentElement.closest(".code-toolbar") ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT;
    }
  });
  const nodes = [];
  while (walker.nextNode()) nodes.push(walker.currentNode);
  for (const node of nodes) {
    const text = node.nodeValue;
    const fragment = document.createDocumentFragment();
    let cursor = 0;
    for (const result of text.matchAll(pattern)) {
      const mark = element("mark", "", result[0]);
      fragment.append(text.slice(cursor, result.index), mark);
      cursor = result.index + result[0].length;
      matches.push({ node: mark });
      if (matches.length >= 2000) break;
    }
    if (cursor) {
      fragment.append(text.slice(cursor));
      node.replaceWith(fragment);
    }
    if (matches.length >= 2000) break;
  }
}

function findSourceMatches(query) {
  const cursor = ensureEditor().getSearchCursor(query, CodeMirror.Pos(0, 0), { caseFold: true });
  editor.operation(() => {
    while (matches.length < 2000 && cursor.findNext()) {
      const from = cursor.from();
      const to = cursor.to();
      matches.push({ from, to, mark: editor.markText(from, to, { className: "search-hit" }) });
    }
  });
}

function updateSearch() {
  clearTimeout(searchTimer);
  clearMatches();
  const query = findInput.value;
  if (!query) { findCount.textContent = ""; return; }
  if (mode === "source") findSourceMatches(query);
  else findPreviewMatches(query);
  if (matches.length) selectMatch(0);
  else findCount.textContent = "0 matches";
}

function styleMatch(match, active) {
  if (match.node) {
    match.node.classList.toggle("active", active);
    if (active) match.node.scrollIntoView({ block: "nearest" });
  } else {
    match.mark.clear();
    match.mark = editor.markText(match.from, match.to, { className: active ? "search-hit-active" : "search-hit" });
    if (active) editor.scrollIntoView({ from: match.from, to: match.to }, 50);
  }
}

function selectMatch(index) {
  if (!matches.length) return;
  if (currentMatch >= 0) styleMatch(matches[currentMatch], false);
  currentMatch = (index + matches.length) % matches.length;
  styleMatch(matches[currentMatch], true);
  findCount.textContent = (currentMatch + 1) + " of " + matches.length + (matches.length === 2000 ? "+" : "");
}

function openFind() {
  findBar.hidden = false;
  findInput.focus();
  findInput.select();
  updateSearch();
}

function closeFind() {
  clearTimeout(searchTimer);
  clearMatches();
  findBar.hidden = true;
  if (mode === "source") editor.focus();
  else readingPane.focus({ preventScroll: true });
}

findInput.addEventListener("input", () => {
  clearTimeout(searchTimer);
  searchTimer = setTimeout(updateSearch, 75);
});
findBar.addEventListener("keydown", event => {
  if (event.key === "Escape") {
    event.preventDefault();
    closeFind();
  } else if (event.key === "Enter" && event.target === findInput) {
    event.preventDefault();
    selectMatch(currentMatch + (event.shiftKey ? -1 : 1));
  }
});

const actions = {
  open: () => send("open"),
  reload: () => send("reload"),
  outline() {
    if (mode !== "preview") return;
    showOutline = !showOutline;
    updateMode();
  },
  preview: () => setMode("preview"),
  source: () => setMode("source"),
  find: openFind,
  findNext: () => selectMatch(currentMatch + 1),
  findPrevious: () => selectMatch(currentMatch - 1),
  closeFind
};

function command(action) {
  if (action !== "open" && !documentData) return;
  if (Object.hasOwn(actions, action)) actions[action]();
}

document.addEventListener("click", event => {
  const button = event.target.closest("button[data-action]");
  if (button && !button.disabled) command(button.dataset.action);
});

window.reader = {
  showDocument,
  jump,
  command,
  setDropTarget(active) { document.getElementById("drop-target").hidden = !active; }
};
