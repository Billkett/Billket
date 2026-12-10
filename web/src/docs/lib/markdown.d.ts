export type Heading = { depth: 2 | 3; text: string; id: string }
export function slugify(text: string): string
export function parseFrontMatter(source: string): { data: Record<string, unknown>; body: string }
export function inline(text: string): string
export function renderMarkdown(body: string, options?: { components?: Record<string, string> }): { html: string; headings: Heading[] }
export function sectionsOf(body: string): { heading: string; id: string; text: string }[]
