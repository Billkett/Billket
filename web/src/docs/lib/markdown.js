// Billket Docs Markdown. Plain ES module with no dependencies, shared by the browser
// (article rendering) and by scripts/docs-build.mjs (validation, search index and
// pre-rendered HTML for search engines), so both always produce the same output.
//
// Supported: front matter, ## / ### headings (with stable ids, or `{#custom-id}`),
// paragraphs, **bold**, _italic_, `code`, [links](/docs/...), images with captions,
// - and 1. lists (one nested level), GFM tables, ``` code ```, > quotes,
// callouts (> [!NOTE] / [!TIP] / [!IMPORTANT] / [!WARNING]), :::steps, :::tabs with
// @tab sections, <kbd> via [[Ctrl]]+[[K]], and {{component}} placeholders filled by
// the caller (for example the plan table generated from plan data).

/** @typedef {{ depth: 2 | 3, text: string, id: string }} Heading */

const escapeHtml = (s) => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')

/** Stable, readable anchor ids: "Add a customer (app)" → "add-a-customer-app". */
export function slugify(text) {
  return String(text).toLowerCase().replace(/<[^>]+>/g, '').replace(/&[a-z]+;/g, '').replace(/[`*_[\]()]/g, '')
    .replace(/[^a-z0-9\p{Script=Devanagari}\s-]/gu, '').trim().replace(/\s+/g, '-').replace(/-+/g, '-')
}

/** Parses the `---` front matter block. Values: strings, numbers, booleans, [a, b] lists. */
export function parseFrontMatter(source) {
  const text = String(source).replace(/\r\n/g, '\n')
  const match = /^---\n([\s\S]*?)\n---\n?/.exec(text)
  if (!match) return { data: {}, body: text }
  const data = {}
  for (const line of match[1].split('\n')) {
    if (!line.trim() || line.trim().startsWith('#')) continue
    const at = line.indexOf(':')
    if (at < 0) throw new Error(`front matter line without ":": ${line}`)
    const key = line.slice(0, at).trim()
    let value = line.slice(at + 1).trim()
    if (value.startsWith('[') && value.endsWith(']')) {
      data[key] = value.slice(1, -1).split(',').map(v => unquote(v.trim())).filter(Boolean)
    } else if (value === 'true' || value === 'false') {
      data[key] = value === 'true'
    } else if (/^-?\d+(\.\d+)?$/.test(value)) {
      data[key] = Number(value)
    } else {
      data[key] = unquote(value)
    }
  }
  return { data, body: text.slice(match[0].length) }
}
const unquote = (v) => (/^(['"]).*\1$/.test(v) ? v.slice(1, -1) : v)

/** Inline formatting. Text is escaped first, so content can never inject HTML. */
export function inline(text) {
  const codes = []
  let out = escapeHtml(text).replace(/`([^`]+)`/g, (_, code) => { codes.push(code); return `\uE000${codes.length - 1}\uE000` })
  out = out
    .replace(/\[\[([^\]]+)\]\]/g, '<kbd>$1</kbd>')
    .replace(/!\[([^\]]*)\]\(([^)\s]+)\)/g, '<img src="$2" alt="$1" loading="lazy" />')
    .replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, (_, label, href) => {
      const external = /^https?:\/\//.test(href)
      return `<a href="${href}"${external ? ' target="_blank" rel="noopener noreferrer"' : ''}>${label}</a>`
    })
    .replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>')
    .replace(/(^|[\s(])_([^_]+)_(?=[\s).,;:!?]|$)/g, '$1<em>$2</em>')
  return out.replace(/\uE000(\d+)\uE000/g, (_, i) => `<code>${codes[Number(i)]}</code>`)
}

const CALLOUTS = { NOTE: 'Note', TIP: 'Tip', IMPORTANT: 'Important', WARNING: 'Warning' }

/**
 * Renders a Markdown body to HTML. Returns the HTML and the ## / ### headings
 * (for the table of contents and the search index).
 * @param {string} body
 * @param {{ components?: Record<string, string> }} [options]
 * @returns {{ html: string, headings: Heading[] }}
 */
export function renderMarkdown(body, options = {}) {
  const components = options.components ?? {}
  const lines = String(body).replace(/\r\n/g, '\n').split('\n')
  const headings = []
  const used = new Set()
  const html = []
  let i = 0

  const headingId = (text, custom) => {
    let id = custom || slugify(text) || 'section'
    let n = 2
    while (used.has(id)) id = `${custom || slugify(text)}-${n++}`
    used.add(id)
    return id
  }

  const isBlockStart = (line) => /^(#{2,3} |```|> |:::|\{\{|- |\* |\d+\. |\|)/.test(line) || /^!\[/.test(line)

  function renderList(start) {
    const ordered = /^\d+\. /.test(lines[start])
    const tag = ordered ? 'ol' : 'ul'
    const items = []
    let j = start
    while (j < lines.length) {
      const line = lines[j]
      const top = ordered ? /^\d+\. (.*)$/.exec(line) : /^[-*] (.*)$/.exec(line)
      if (top) { items.push({ text: top[1], children: [] }); j++; continue }
      const nested = /^ {2,4}[-*] (.*)$/.exec(line)
      if (nested && items.length) { items[items.length - 1].children.push(nested[1]); j++; continue }
      const continued = /^ {2,4}(\S.*)$/.exec(line)
      if (continued && items.length) { items[items.length - 1].text += ' ' + continued[1]; j++; continue }
      break
    }
    const body = items.map(item => `<li>${inline(item.text)}${item.children.length ? `<ul>${item.children.map(c => `<li>${inline(c)}</li>`).join('')}</ul>` : ''}</li>`).join('')
    return { html: `<${tag}>${body}</${tag}>`, next: j }
  }

  function renderTable(start) {
    const rows = []
    let j = start
    while (j < lines.length && lines[j].startsWith('|')) { rows.push(lines[j]); j++ }
    const cells = (row) => row.replace(/^\||\|$/g, '').split('|').map(c => c.trim())
    const head = cells(rows[0])
    const aligns = rows[1] && /^\|?\s*:?-{2,}/.test(rows[1]) ? cells(rows[1]).map(c => (c.endsWith(':') ? (c.startsWith(':') ? 'center' : 'right') : '')) : []
    const bodyRows = rows.slice(aligns.length ? 2 : 1)
    const td = (tagName, c, k) => `<${tagName}${aligns[k] ? ` style="text-align:${aligns[k]}"` : ''}${tagName === 'th' ? ' scope="col"' : ''}>${inline(c)}</${tagName}>`
    const table = `<div class="docs-table" role="region" tabindex="0" aria-label="Table"><table><thead><tr>${head.map((c, k) => td('th', c, k)).join('')}</tr></thead><tbody>${bodyRows.map(r => `<tr>${cells(r).map((c, k) => td('td', c, k)).join('')}</tr>`).join('')}</tbody></table></div>`
    return { html: table, next: j }
  }

  /** Renders lines [from, to) as a nested document (callout bodies, steps, tabs). */
  function nested(innerLines) {
    const result = renderMarkdown(innerLines.join('\n'), options)
    // Headings inside containers are not expected; keep ids unique anyway.
    for (const h of result.headings) headings.push(h)
    return result.html
  }

  while (i < lines.length) {
    const line = lines[i]
    if (!line.trim()) { i++; continue }

    const heading = /^(#{2,3}) (.+?)(?:\s*\{#([a-z0-9-]+)\})?\s*$/.exec(line)
    if (heading) {
      const depth = heading[1].length
      const id = headingId(heading[2], heading[3])
      headings.push({ depth, text: heading[2].replace(/[`*_]/g, ''), id })
      html.push(`<h${depth} id="${id}"><a class="docs-anchor" href="#${id}" aria-label="Link to this section">#</a>${inline(heading[2])}</h${depth}>`)
      i++; continue
    }

    if (line.startsWith('```')) {
      const lang = line.slice(3).trim()
      const code = []
      i++
      while (i < lines.length && !lines[i].startsWith('```')) code.push(lines[i++])
      i++
      html.push(`<div class="docs-code"><pre${lang ? ` data-lang="${escapeHtml(lang)}"` : ''}><code>${escapeHtml(code.join('\n'))}</code></pre><button type="button" class="docs-copy" data-copy>Copy</button></div>`)
      continue
    }

    const component = /^\{\{([a-z0-9-]+)\}\}$/.exec(line.trim())
    if (component) {
      const content = components[component[1]]
      if (content === undefined) throw new Error(`unknown component {{${component[1]}}}`)
      html.push(content)
      i++; continue
    }

    if (line.startsWith(':::steps')) {
      const inner = []
      i++
      while (i < lines.length && lines[i].trim() !== ':::') inner.push(lines[i++])
      i++
      html.push(`<div class="docs-steps">${nested(inner)}</div>`)
      continue
    }

    if (line.startsWith(':::tabs')) {
      const tabs = []
      i++
      while (i < lines.length && lines[i].trim() !== ':::') {
        const tab = /^@tab (.+)$/.exec(lines[i])
        if (tab) tabs.push({ label: tab[1].trim(), lines: [] })
        else if (tabs.length) tabs[tabs.length - 1].lines.push(lines[i])
        i++
      }
      i++
      const group = `tabs-${html.length}`
      const buttons = tabs.map((t, k) => `<button type="button" role="tab" id="${group}-t${k}" aria-controls="${group}-p${k}" aria-selected="${k === 0}" tabindex="${k === 0 ? 0 : -1}">${escapeHtml(t.label)}</button>`).join('')
      const panels = tabs.map((t, k) => `<div role="tabpanel" id="${group}-p${k}" aria-labelledby="${group}-t${k}" data-label="${escapeHtml(t.label)}"${k === 0 ? '' : ' hidden'}>${nested(t.lines)}</div>`).join('')
      html.push(`<div class="docs-tabs" data-tabs><div role="tablist" aria-label="Choose where you use Billket">${buttons}</div>${panels}</div>`)
      continue
    }

    if (line.startsWith('> ')) {
      const quote = []
      while (i < lines.length && (lines[i].startsWith('> ') || lines[i] === '>')) quote.push(lines[i++].replace(/^> ?/, ''))
      const kind = /^\[!(NOTE|TIP|IMPORTANT|WARNING)\]\s*$/.exec(quote[0] ?? '')
      if (kind) {
        const type = kind[1].toLowerCase()
        html.push(`<aside class="docs-callout docs-callout-${type}" role="note"><p class="docs-callout-title">${CALLOUTS[kind[1]]}</p>${nested(quote.slice(1))}</aside>`)
      } else {
        html.push(`<blockquote>${nested(quote)}</blockquote>`)
      }
      continue
    }

    const image = /^!\[([^\]]*)\]\(([^)\s]+)(?:\s+"([^"]*)")?\)\s*$/.exec(line)
    if (image) {
      const [, alt, src, caption] = image
      html.push(`<figure class="docs-figure"><button type="button" class="docs-zoom" data-zoom="${escapeHtml(src)}" aria-label="Enlarge image: ${escapeHtml(alt)}"><img src="${escapeHtml(src)}" alt="${escapeHtml(alt)}" loading="lazy" decoding="async" /></button>${caption ? `<figcaption>${inline(caption)}</figcaption>` : ''}</figure>`)
      i++; continue
    }

    if (/^([-*]|\d+\.) /.test(line)) { const list = renderList(i); html.push(list.html); i = list.next; continue }
    if (line.startsWith('|')) { const table = renderTable(i); html.push(table.html); i = table.next; continue }

    const para = []
    while (i < lines.length && lines[i].trim() && !(para.length && isBlockStart(lines[i]))) para.push(lines[i++].trim())
    html.push(`<p>${inline(para.join(' '))}</p>`)
  }

  return { html: html.join('\n'), headings }
}

/** Text of a Markdown body split by ## sections, for the search index. */
export function sectionsOf(body) {
  const out = [{ heading: '', id: '', text: [] }]
  const used = new Set()
  for (const raw of String(body).replace(/\r\n/g, '\n').split('\n')) {
    const h = /^## (.+?)(?:\s*\{#([a-z0-9-]+)\})?\s*$/.exec(raw)
    if (h) {
      let id = h[2] || slugify(h[1]); let n = 2
      while (used.has(id)) id = `${h[2] || slugify(h[1])}-${n++}`
      used.add(id)
      out.push({ heading: h[1].replace(/[`*_]/g, ''), id, text: [] })
      continue
    }
    if (/^### /.test(raw)) used.add(slugify(raw.slice(4)))
    const line = raw.replace(/^(#{3}|>|[-*]|\d+\.|:::\w*|@tab)\s*/, '').replace(/\[!(NOTE|TIP|IMPORTANT|WARNING)\]/, '')
      .replace(/!\[[^\]]*\]\([^)]*\)/g, '').replace(/\[([^\]]+)\]\([^)]*\)/g, '$1').replace(/\[\[([^\]]+)\]\]/g, '$1')
      .replace(/[`*|]/g, ' ').replace(/(^|\s)_([^_]+)_/g, '$1$2').replace(/\{\{[a-z0-9-]+\}\}/g, '').replace(/^:::$/, '').replace(/-{3,}/g, ' ').trim()
    if (line) out[out.length - 1].text.push(line)
  }
  return out.map(s => ({ heading: s.heading, id: s.id, text: s.text.join(' ').replace(/\s+/g, ' ').trim() })).filter(s => s.heading || s.text)
}
