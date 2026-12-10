import { describe, expect, it } from 'vitest'
import { DEFAULT_DECLARATION, designFromLog, designPayload } from './billDesign'
import type { LogRecord } from './syncLog'

const rec = (data: Record<string, unknown>) => ({ entity: 'txn_invoice_settings', uid: 'x', data } as unknown as LogRecord)

describe('bill design', () => {
  it('reads the app record, merging later changes and old theme names', () => {
    const design = designFromLog([rec({ theme_style: 'modern_band', show_hsn_column: 0, primary_color_hex: '#065F46' }), rec({ show_po_details: 1 })])
    expect(design).toMatchObject({ theme_style: 'billbook_stylish', show_hsn_column: false, show_po_details: true, show_unit_column: true, primary_color_hex: '#065F46' })
  })
  it('never sends empty values for columns the phone requires', () => {
    const payload = designPayload({ ...designFromLog([]), declaration_text: '  ', custom_title_override: '' })
    expect(payload.declaration_text).toBe(DEFAULT_DECLARATION)
    expect(payload.custom_title_override).toBeNull()
    expect(payload.show_hsn_column).toBe(1)
    expect(payload).not.toHaveProperty('business_id')
  })
})
