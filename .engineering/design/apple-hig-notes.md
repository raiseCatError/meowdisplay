# Apple HIG notes (read 2026-12-15 from developer.apple.com, paraphrased)

## Onboarding
- Ideally people learn by using the app; if onboarding is needed it should be fast, fun and optional,
  and happen after launch completes (not part of launch).
- Teach through interactivity: let people safely perform the action rather than watch instructions.
- Prefer context-specific tips near the relevant UI (TipKit) over one long flow.
- A prerequisite flow must be brief and not ask people to memorise much.
- An optional tutorial skipped at first launch must not reappear, but must be findable later
  (help/settings).
- Teach the app, not the system or device.
- Postpone nonessential setup; ship sensible defaults.
- If the app cannot function without a permission, the request may be part of onboarding, with the
  why and the benefit; otherwise ask when the person first uses the feature.

## Requesting permission (Privacy)
- Ask only when clearly needed, ideally when the feature is used; avoid launch-time requests unless
  the app cannot function without it and the reason is obvious.
- Purpose strings: one brief, complete, active sentence saying how and why; sentence case; period.
- Pre-alert custom screens (before a system alert): exactly ONE button, titled like "Continue" or
  "Next", that opens the system alert. No cancel, no close, no other actions. Do not title it
  "Allow". Do not show an image of the system alert, imitate a request, annotate the screen behind
  the alert, or offer incentives.

## Materials / Liquid Glass
- Liquid Glass is the functional layer for controls and navigation that floats above content.
- Do NOT use Liquid Glass in the content layer (app backgrounds, cards of content); use standard
  materials there. Exception: transient interactive controls (sliders, toggles) while active.
- Use it sparingly on custom controls; limit to the most important functional elements.
- Regular variant: for text-heavy components (alerts, sidebars, popovers) or busy backgrounds.
- Clear variant: only over visually rich media (photos, video). Add a ~35% dark dimming layer when
  the underlying content is bright.
- Reduce Transparency / Increase Contrast change glass appearance; system components adapt.
- On materials use vibrant system colours for legibility; pick materials by meaning, not colour.

## Consequences for MeowDisplay
- Floating controls over the live Mac stream = controls over video: clear glass + dimming, glyphs
  ABOVE the glass (the 2.3 fix removed a GlassEffectContainer that drew glass over the glyphs).
- Home's per-Mac glass cards are content-layer glass: rethink in the overhaul.
- macOS Screen Recording / Accessibility are granted in System Settings, not by an in-app alert:
  guidance may show what to do, but must not picture the system alert itself; one Continue-style
  action before any system prompt.
- iOS Local Network prompt: any pre-alert screen gets one "Continue" button that triggers it.
