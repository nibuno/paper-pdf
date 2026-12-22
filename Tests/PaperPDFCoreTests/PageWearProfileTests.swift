import Testing

@testable import PaperPDFCore

@Test("Handling appears only after a page is revisited")
func pageWearStartsOnRevisit() {
  #expect(PageWearProfile(visitCount: -1).handling == 0)
  #expect(PageWearProfile(visitCount: 0).handling == 0)
  #expect(PageWearProfile(visitCount: 1).handling == 0)
  #expect(PageWearProfile(visitCount: 2).handling > 0)
}

@Test("Handling grows smoothly and stops at saturation")
func pageWearGrowsSmoothly() {
  let values = (2...40).map { PageWearProfile(visitCount: $0).handling }
  #expect(values == values.sorted())
  // Neighbouring visit counts never jump by more than a small step.
  for (previous, next) in zip(values, values.dropFirst()) {
    #expect(next - previous <= 0.26)
  }
  #expect(PageWearProfile(visitCount: PageWearProfile.saturationVisits).handling == 1)
  #expect(PageWearProfile(visitCount: 10_000).handling == 1)
}

@Test("Handling alpha stays faint")
func pageWearAlphaIsBounded() {
  let profile = PageWearProfile(visitCount: 10_000)
  #expect(profile.handlingAlpha == PageWearProfile.maximumHandlingAlpha)
  #expect(profile.handlingAlpha <= 0.25)
}
