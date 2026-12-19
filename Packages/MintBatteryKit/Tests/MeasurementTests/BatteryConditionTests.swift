import Testing
@testable import Measurement

@Test func conditionTextMapsToNormalOrServiceRecommended() {
    for text in ["Good", "Normal", "good", " GOOD\n", "normal "] {
        #expect(BatteryCondition(systemProfilerText: text) == .normal, "\(text)")
    }
    for text in ["Fair", "Poor", "Check Battery", "Permanent Battery Failure", "Service Recommended", " poor ", "service recommended"] {
        #expect(BatteryCondition(systemProfilerText: text) == .serviceRecommended, "\(text)")
    }
}

@Test func unknownConditionTextIsNil() {
    for text in ["", " ", "Unknown", "Good Battery", "정상", "서비스가 권장됨", "Gut", "Replace Soon", "Good\u{0}"] {
        #expect(BatteryCondition(systemProfilerText: text) == nil, "\(text)")
    }
}

@Test func conditionIsStoredAsStableText() {
    #expect(BatteryCondition.normal.rawValue == "normal")
    #expect(BatteryCondition.serviceRecommended.rawValue == "service_recommended")
}
