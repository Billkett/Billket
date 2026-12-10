import { describe, expect, it } from 'vitest'
import { appLink, isAppPath, onAppAddress, onSiteAddress, siteRedirect, websiteLink } from './sites'

const sites = { site: 'https://www.billket.com', app: 'https://app.billket.com' }
const go = (href: string) => siteRedirect(href, sites)

describe('website and app addresses', () => {
  it('keeps website pages on www', () => {
    for (const path of ['/', '/docs', '/docs/billing/create-invoice', '/docs/billing/create-invoice/', '/privacy', '/terms', '/account-deletion', '/home']) {
      expect(go(`https://www.billket.com${path}`)).toBeNull()
    }
  })

  it('never opens the app on www: app pages move to app.billket.com with path, query and section', () => {
    expect(go('https://www.billket.com/login')).toBe('https://app.billket.com/login')
    expect(go('https://www.billket.com/sales/123')).toBe('https://app.billket.com/sales/123')
    expect(go('https://www.billket.com/login?plan=gold')).toBe('https://app.billket.com/login?plan=gold')
    expect(go('https://www.billket.com/subscription?plan=silver#pay')).toBe('https://app.billket.com/subscription?plan=silver#pay')
  })

  it('keeps unknown addresses on www so the website can say "page not found"', () => {
    for (const path of ['/nothing-here', '/pricing-old', '/admin', '/salesman']) {
      expect(go(`https://www.billket.com${path}`)).toBeNull()
    }
    expect(isAppPath('/sales')).toBe(true)
    expect(isAppPath('/sales/123/')).toBe(true)
    expect(isAppPath('/salesman')).toBe(false)
    expect(isAppPath('/')).toBe(false)
    expect(onSiteAddress('https://www.billket.com/x', sites)).toBe(true)
    expect(onSiteAddress('https://app.billket.com/x', sites)).toBe(false)
    expect(onSiteAddress('http://localhost:5173/x', sites)).toBe(false)
  })

  it('keeps the app on app.billket.com and sends website pages to www', () => {
    for (const path of ['/', '/login', '/sales', '/settings/business', '/account-deletion']) {
      expect(go(`https://app.billket.com${path}`)).toBeNull()
    }
    expect(go('https://app.billket.com/docs/gst/e-way-bills#rules')).toBe('https://www.billket.com/docs/gst/e-way-bills#rules')
    expect(go('https://app.billket.com/privacy')).toBe('https://www.billket.com/privacy')
    expect(go('https://app.billket.com/home')).toBe('https://www.billket.com/')
  })

  it('does nothing on localhost or when only one address is configured', () => {
    expect(go('http://localhost:5173/sales')).toBeNull()
    expect(siteRedirect('https://www.billket.com/sales', { site: 'https://www.billket.com', app: '' })).toBeNull()
    expect(siteRedirect('https://billket.com/sales', { site: 'https://billket.com', app: 'https://billket.com' })).toBeNull()
  })

  it('knows when it is on the app address', () => {
    expect(onAppAddress('https://app.billket.com/', sites)).toBe(true)
    expect(onAppAddress('https://www.billket.com/', sites)).toBe(false)
    expect(onAppAddress('http://localhost:5173/', sites)).toBe(false)
  })

  it('builds app links from the website', () => {
    expect(appLink('/login?plan=gold', sites)).toBe('https://app.billket.com/login?plan=gold')
    expect(appLink('/login', { site: 'https://www.billket.com', app: '' })).toBe('/login')
    expect(websiteLink('/', sites)).toBe('https://www.billket.com/')
    expect(websiteLink('/', { site: 'https://www.billket.com', app: '' })).toBe('/')
  })
})
