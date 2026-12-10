import type { Business } from '../../lib/api'
import { billProfile, designFromLog, lookOf, readLogo } from '../../lib/billDesign'
import type { LogRecord } from '../../lib/syncLog'
import type { SheetDoc } from './PrintSheet'

/**
 * The parts every printed document shares: the business header, colour, look and
 * signature, all taken from the app's bill design settings.
 * Counter slips (compact look) are for sales bills only, so other documents print on A4.
 */
export function businessSheetParts(business: Business, records: LogRecord[] | undefined) {
  const design = designFromLog(records)
  const profile = billProfile(records)
  const name = design.business_name_override || business.name
  const look = lookOf(design.theme_style)
  const parts: Pick<SheetDoc, 'seller' | 'accent' | 'look' | 'page' | 'signature'> = {
    seller: {
      name,
      logo: readLogo(business.id),
      logoAt: design.logo_placement,
      lines: [
        [business.address, business.city, business.state, business.pinCode].filter(Boolean).join(', '),
        [(profile.phone || business.phone) && `Phone ${profile.phone || business.phone}`, profile.email || business.email].filter(Boolean).join(' · '),
        [business.gstin && `GSTIN ${business.gstin}`, (business.pan || profile.pan) && `PAN ${business.pan || profile.pan}`].filter(Boolean).join(' · '),
      ],
    },
    accent: design.primary_color_hex,
    look: look === 'compact' ? 'grid' : look,
    page: 'a4',
    signature: { business: name, label: profile.signature, at: design.signature_placement },
  }
  return parts
}
