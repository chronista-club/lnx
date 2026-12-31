// Action: mem_1CiZRoX7UMJEH7P5ECQffs
// Shared data contract for Unison sibling product portals ({{app}}.anycreative.tech).

export type Locale = 'ja' | 'en'

export interface LocalizedText {
  ja: string
  en: string
}

export interface DownloadAction {
  id: 'mac-dmg' | 'app-store'
  label: LocalizedText
  sublabel: LocalizedText
  badge?: LocalizedText
  href: string | null
  available: boolean
  primary: boolean
}

export interface PortalPillar {
  id: string
  eyebrow: string
  title: LocalizedText
  body: LocalizedText
  highlights: LocalizedText[]
}

export interface SupportedGear {
  id: string
  maker: string
  model: string
  category: LocalizedText
  highlights: LocalizedText
}

export interface EcosystemApp {
  id: string
  name: string
  role: LocalizedText
  summary: LocalizedText
  href?: string
}

export interface GuideStep {
  step: string
  title: LocalizedText
  body: LocalizedText
  code?: string
}

export interface GuideSection {
  id: string
  title: LocalizedText
  body: LocalizedText
  bullets: LocalizedText[]
  code?: string
}

export interface PermissionDisclosure {
  id: string
  title: LocalizedText
  purpose: LocalizedText
  detail: LocalizedText
}

export interface FaqItem {
  q: LocalizedText
  a: LocalizedText
}

export interface PortalSpec {
  slug: string
  domain: string
  appName: string
  conceptName: string
  publisher: string
  corporateUrl: string
  contactUrl: string
  repoUrl: string
  issuesUrl: string
  hero: {
    eyebrow: LocalizedText
    tagline: LocalizedText
    lead: LocalizedText
    motto: string
    platforms: LocalizedText
  }
  pillars: PortalPillar[]
  gears: SupportedGear[]
  ecosystemApps: EcosystemApp[]
  guide: {
    intro: LocalizedText
    quickSteps: GuideStep[]
    sections: GuideSection[]
  }
  privacy: {
    updatedAt: string
    summary: LocalizedText
    principles: LocalizedText[]
    permissions: PermissionDisclosure[]
    contactNote: LocalizedText
  }
  support: {
    intro: LocalizedText
    requirements: {
      label: LocalizedText
      value: LocalizedText
    }[]
    faqs: FaqItem[]
  }
}
