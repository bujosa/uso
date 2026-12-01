import Foundation
import Testing

@testable import Uso

struct QuotaParsingTests {
    private func parse(_ json: String) -> [String: Any] {
        JSON.object(from: Data(json.utf8))!
    }

    @Test func grokBotUsesItsOwnWeeklyPercentage() {
        let snapshot = QuotaParsing.grokBot(
            parse(
                """
                {"usagePercent":63.9694,"nextResetTimestampUtc":"2026-10-13T22:55:39.818Z","grokPlanLabel":"Grok Bot Plan","cursorPlanName":"Ultra"}
                """))
        #expect(snapshot.tone == .ready)
        #expect(snapshot.bars.first?.usedPercent == 63.9694)
        #expect(snapshot.headline == "36% left")
        #expect(MenuTicker.lines(from: [snapshot]) == ["Grok Bot 36%"])
        #expect(snapshot.note?.contains("Separate from Grok Build") == true)
    }

    @Test(arguments: [
        "{}", "{\"usagePercent\":null}", "{\"usagePercent\":true}", "{\"usagePercent\":-1}",
        "{\"usagePercent\":\"nan\"}",
    ])
    func grokBotNeverInventsUnusedQuota(json: String) {
        let snapshot = QuotaParsing.grokBot(parse(json))
        #expect(snapshot.tone == .failed)
        #expect(snapshot.bars.isEmpty)
        #expect(MenuTicker.lines(from: [snapshot]).isEmpty)
    }

    @Test(arguments: [0.0, 1.0, 100.0, 125.0])
    func grokBotAcceptsZeroAndOverage(used: Double) {
        let snapshot = QuotaParsing.grokBot(["usagePercent": used])
        #expect(snapshot.tone == .ready)
        #expect(snapshot.bars.first?.usedPercent == used)
        if used >= 100 { #expect(snapshot.headline == "0% left") }
    }

    @Test func grokBotPooledAllowanceDoesNotBecomePersonalQuota() {
        let snapshot = QuotaParsing.grokBot(["usagePercent": 12, "usesPooledEnterpriseAllowance": true])
        #expect(snapshot.tone == .missing)
        #expect(snapshot.bars.isEmpty)
    }

    @Test func grokBotTrialHasExplicitLabel() {
        let snapshot = QuotaParsing.grokBot(["usagePercent": 80, "sandTrialExpiresAt": "2100-01-01T00:00:00Z"])
        #expect(snapshot.bars.first?.label == "Trial")
    }

    @Test func grokBotUnifiedDoesNotInventASecondWeek() {
        let snapshot = QuotaParsing.grokBot(
            parse(
                """
                {"isUnified":true,"usagePercent":8.693925444534706,"grokPlanLabel":"SuperGrok Heavy","cursorPlanName":"Ultra","billingBrand":"SAND_BILLING_BRAND_GROK"}
                """))
        #expect(snapshot.tone == .ready)
        #expect(snapshot.bars.isEmpty)
        #expect(snapshot.headline == "Shared weekly pool")
        #expect(snapshot.plan == "Ultra · SuperGrok Heavy")
        #expect(snapshot.note?.contains("same weekly pool") == true)
        #expect(snapshot.sharedPool == .member)
        #expect(MenuTicker.lines(from: [snapshot]).isEmpty)
    }

    @Test func grokUnifiedTurnsProductSharesIntoMixNotExtraMeters() {
        let snapshot = QuotaParsing.grok(
            parse(
                """
                {"creditUsagePercent":8,"isUnifiedBillingUser":true,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","end":"2026-11-03T22:48:40.363Z"},"productUsage":[{"product":"Cursor","usagePercent":6},{"product":"GrokBot","usagePercent":2}],"prepaidBalance":{"val":1500}}
                """), plan: "SuperGrok Heavy")
        #expect(snapshot.bars.map(\.id) == ["credits"])
        #expect(snapshot.bars.first?.label == "Week")
        #expect(snapshot.bars.first?.usedPercent == 8)
        #expect(snapshot.headline == "92% left")
        #expect(snapshot.lines == ["Mix · Cursor 6% · Grok Bot 2%", "Prepaid $15"])
        #expect(snapshot.note?.contains("shared weekly pool") == true)
        #expect(snapshot.sharedPool == .member)
        #expect(MenuTicker.lines(from: [snapshot]) == ["Grok 92%"])
    }

    @Test func grokLegacyKeepsProductMeters() {
        let snapshot = QuotaParsing.grok(
            ["creditUsagePercent": 12, "productUsage": [["product": "GrokBuild", "usagePercent": 40]]], plan: "Grok")
        #expect(snapshot.bars.map(\.id) == ["credits", "GrokBuild"])
        #expect(snapshot.bars.map(\.label) == ["Period", "Build"])
        #expect(snapshot.note == nil)
    }

    @Test func cursorMergedUsesSharedWeekAndDropsTheDuplicateApiBar() {
        let reset = Date(timeIntervalSince1970: 1_762_207_720)
        let snapshot = QuotaParsing.cursor(
            period: [
                "planUsage": ["autoPercentUsed": 8.693925444534706, "apiPercentUsed": 8.693925444534706]
            ], plan: "Ultra", merged: true, includedReset: reset, tokenLine: "12 in · 4 out · 0 cache",
            modelLine: nil)
        #expect(snapshot.bars.map(\.id) == ["week"])
        #expect(snapshot.bars.first?.label == "Week")
        #expect(snapshot.headline == "91% left")
        #expect(snapshot.lines == ["12 in · 4 out · 0 cache"])
        #expect(snapshot.note?.contains("shared with Grok") == true)
        #expect(snapshot.sharedPool == .owner)
        #expect(MenuTicker.lines(from: [snapshot]) == ["X 91%"])
    }

    @Test func cursorLegacyKeepsAutoIncludedAndApi() {
        let snapshot = QuotaParsing.cursor(
            period: [
                "planUsage": [
                    "autoPercentUsed": 10, "apiPercentUsed": 3, "limit": 2000, "includedSpend": 500,
                    "remaining": 1500,
                ]
            ], plan: "Pro", merged: false, includedReset: nil, tokenLine: "", modelLine: nil)
        #expect(snapshot.bars.map(\.id) == ["auto", "included", "api"])
        #expect(snapshot.bars.first?.detail == "Other models")
        #expect(snapshot.headline == "90% left")
        #expect(snapshot.note == nil)
        #expect(MenuTicker.lines(from: [snapshot]) == ["Cursor Auto 90%", "Cursor $15"])
    }

    @Test func unifiedLayoutFoldsMembersIntoOneWeekAndKeepsGemini() {
        let grok = QuotaParsing.grok(
            parse(
                """
                {"creditUsagePercent":8,"isUnifiedBillingUser":true,"productUsage":[{"product":"Cursor","usagePercent":6},{"product":"GrokBot","usagePercent":2}],"prepaidBalance":{"val":1500}}
                """), plan: "SuperGrok Heavy")
        let bot = QuotaParsing.grokBot(["isUnified": true, "usagePercent": 8.693925444534706])
        let cursor = QuotaParsing.cursor(
            period: ["planUsage": ["autoPercentUsed": 8.693925444534706, "apiPercentUsed": 8.693925444534706]],
            plan: "Ultra", merged: true, includedReset: nil, tokenLine: "12 in · 4 out", modelLine: nil)
        let gemini = QuotaParsing.gemini(
            parse(
                """
                {"groups":[{"displayName":"Gemini models","buckets":[
                  {"bucketId":"gemini-weekly","window":"weekly","remainingFraction":1},
                  {"bucketId":"gemini-5h","window":"5h","remainingFraction":1}
                ]}]}
                """), plan: "Free")
        let presented = UnifiedBilling.present([grok, bot, cursor, gemini], keepMember: { _ in false })
        #expect(presented.map(\.id) == ["cursor", "gemini"])
        #expect(presented[0].name == "X Subscription")
        #expect(presented[0].plan == "Ultra · SuperGrok Heavy")
        #expect(presented[0].lines == ["12 in · 4 out", "Mix · Cursor 6% · Grok Bot 2%", "Prepaid $15"])
        #expect(presented[1].name == "Gemini")
        #expect(MenuTicker.lines(from: presented) == ["X 91%", "Gemini 5h 100%", "Gemini wk 100%"])
        #expect(UnifiedBilling.present([grok, bot], keepMember: { _ in false }).map(\.id) == ["grok", "grok-bot"])
        let shownGrok = UnifiedBilling.present([grok, bot, cursor], keepMember: { $0 == "grok" })
        #expect(shownGrok.map(\.id) == ["grok", "cursor"])
        #expect(shownGrok[0].bars.isEmpty)
    }

    @Test func claudeSortsWindowsAndUsesNewPercentages() {
        let snapshot = QuotaParsing.claude(
            parse(
                """
                {"limits":[
                  {"kind":"weekly_scoped","percent":2,"scope":{"model":{"id":"fixture-model","display_name":"Fable"}}},
                  {"kind":"weekly_all","percent":11},
                  {"kind":"session","percent":5}
                ],"five_hour":{"utilization":99},"seven_day":{"utilization":88}}
                """), plan: "Max")
        #expect(snapshot.bars.map(\.label) == ["Session", "Week", "Fable week"])
        #expect(snapshot.bars.map(\.usedPercent) == [5, 11, 2])
        #expect(snapshot.headline == "95% left")
        #expect(MenuTicker.lines(from: [snapshot]) == ["Claude 5h 95%", "Claude wk 89%"])
    }

    @Test func claudeWeekCarriesFableShareFromItsLimit() {
        let snapshot = QuotaParsing.claude(
            parse(
                """
                {"limits":[
                  {"kind":"weekly_all","percent":13},
                  {"kind":"weekly_scoped","percent":2,"is_active":false,"scope":{"model":{"id":null,"display_name":"Fable"}}}
                ],"weekly_scoped_shares":[{"limit_index":1,"used_percent_of_weekly":1,"allowance_percent_of_weekly":50}]}
                """), plan: "Ultra")
        let week = snapshot.bars.first { $0.id == "weekly_all" }
        #expect(week?.share == MeterShare(label: "Fable", usedPercent: 1, capPercent: 50))
        #expect(snapshot.bars.first { $0.label == "Fable week" }?.share == nil)
    }

    @Test func claudeWeekShareToleratesMissingOrOddFields() {
        let noIndex = QuotaParsing.claude(
            parse(
                """
                {"limits":[{"kind":"weekly_all","percent":40}],
                 "weekly_scoped_shares":[{"used_percent_of_weekly":12,"allowance_percent_of_weekly":100}]}
                """), plan: "Max")
        #expect(noIndex.bars.first?.share == MeterShare(label: "Model", usedPercent: 12, capPercent: nil))
        let none = QuotaParsing.claude(
            parse(#"{"limits":[{"kind":"weekly_all","percent":40}],"weekly_scoped_shares":[{"limit_index":0}]}"#),
            plan: "Max")
        #expect(none.bars.first?.share == nil)
    }

    @Test func claudePartialLimitsKeepLegacySessionAndWeek() {
        let snapshot = QuotaParsing.claude(
            parse(
                """
                {"limits":[{"kind":"weekly_scoped","percent":27,"scope":{"model":{"display_name":"Fable"}}}],
                 "five_hour":{"utilization":5},"seven_day":{"utilization":11},"seven_day_overage_included":{"utilization":27}}
                """), plan: "Max")
        #expect(snapshot.bars.map(\.label) == ["Session", "Week", "Fable week"])
        #expect(snapshot.bars.map(\.usedPercent) == [5, 11, 27])
    }

    @Test func claudeLegacyIncludesModelAndSurfaceLimits() {
        let snapshot = QuotaParsing.claude(
            parse(
                """
                {"five_hour":{"utilization":0},"seven_day":{"utilization":1},
                 "seven_day_opus":{"utilization":44},"seven_day_sonnet":{"utilization":55},
                 "seven_day_overage_included":{"utilization":66},"seven_day_oauth_apps":{"utilization":77},
                 "seven_day_cowork":{"utilization":88},"extra_usage":{"is_enabled":true,"utilization":12.5}}
                """), plan: "Max")
        #expect(snapshot.bars.map(\.usedPercent) == [0, 1, 44, 55, 66, 77, 88])
        #expect(snapshot.lines == ["Extra usage 13% used"])
    }

    @Test func claudeDifferentModelIDsStayDistinct() {
        let snapshot = QuotaParsing.claude(
            parse(
                """
                {"limits":[
                  {"kind":"weekly_scoped","percent":22,"scope":{"model":{"id":"model-a","display_name":"Model"}}},
                  {"kind":"weekly_scoped","percent":33,"scope":{"model":{"id":"model-b","display_name":"Model"}}}
                ]}
                """), plan: "Max")
        #expect(snapshot.bars.count == 2)
        #expect(Set(snapshot.bars.map(\.id)).count == 2)
    }

    @Test(arguments: [
        "{}", "{\"limits\":[{\"kind\":\"future_kind\",\"percent\":0}]}", "{\"five_hour\":{\"utilization\":true}}",
        "{\"five_hour\":{\"utilization\":\"inf\"}}",
    ])
    func claudeInvalidWindowsFailInsteadOfReportingFullQuota(json: String) {
        let snapshot = QuotaParsing.claude(parse(json), plan: "Max")
        #expect(snapshot.tone == .failed)
        #expect(snapshot.bars.isEmpty)
    }

    @Test func claudeInactiveSessionIsOmittedAndDoesNotComeBackFromLegacy() {
        let snapshot = QuotaParsing.claude(
            parse(
                """
                {"limits":[
                  {"kind":"session","percent":3,"is_active":false,"resets_at":"2026-10-30T23:30:00Z"},
                  {"kind":"weekly_all","percent":68,"is_active":true,"resets_at":"2026-11-02T00:00:00Z"},
                  {"kind":"weekly_scoped","percent":7,"is_active":false,"scope":{"model":{"display_name":"Fable"}}}
                ],"five_hour":{"utilization":99},"seven_day":{"utilization":88}}
                """), plan: "Ultra")
        #expect(snapshot.bars.map(\.label) == ["Week", "Fable week"])
        #expect(snapshot.bars.map(\.usedPercent) == [68, 7])
        #expect(snapshot.headline == "32% left")
        #expect(MenuTicker.lines(from: [snapshot]) == ["Claude wk 32%"])
    }

    @Test func claudeMissingActiveFlagKeepsTheSessionBar() {
        let snapshot = QuotaParsing.claude(
            parse(
                """
                {"limits":[
                  {"kind":"session","percent":5},
                  {"kind":"weekly_all","percent":11}
                ]}
                """), plan: "Max")
        #expect(snapshot.bars.map(\.label) == ["Session", "Week"])
        #expect(MenuTicker.lines(from: [snapshot]) == ["Claude 5h 95%", "Claude wk 89%"])
    }

    @Test func claudeShowsApiCreditsExtraUsageAndABankedReset() {
        let snapshot = QuotaParsing.claude(
            parse(
                """
                {"limits":[{"kind":"weekly_all","percent":40,"is_active":true}],
                 "mystery_window":{
                   "utilization":20,
                   "limit_dollars":250,
                   "used_dollars":50,
                   "remaining_dollars":200,
                   "resets_at":"2026-11-05T07:59:00Z"
                 },
                 "extra_usage":{"is_enabled":false,"credits_ever_enabled":true,"user_disabled":true},
                 "amber_cistern_offer":{"title":"Full reset","expires_at":"2026-11-30T23:59:00Z"}}
                """), plan: "Ultra")
        #expect(snapshot.bars.map(\.id) == ["weekly_all", "api"])
        #expect(snapshot.bars[1].label == "API credits")
        #expect(snapshot.bars[1].usedPercent == 20)
        #expect(snapshot.bars[1].detail.hasPrefix("$200 left"))
        #expect(snapshot.lines.contains("Extra usage off"))
        #expect(snapshot.lines.contains(where: { $0.hasPrefix("Full reset available") }))
        #expect(MenuTicker.lines(from: [snapshot]) == ["Claude wk 60%", "Claude API $200"])
    }

    @Test func claudeBreakdownDoesNotChangeRemainingQuota() {
        let snapshot = QuotaParsing.claude(
            parse(
                """
                {"five_hour":{"utilization":25},"seven_day_breakdown":{"rows":[
                  {"display_name":"Claude Code","percent":70},{"display_name":"Web","percent":30}]
                }}
                """), plan: "Max")
        #expect(snapshot.headline == "75% left")
        #expect(snapshot.lines == ["Mix · Claude Code 70% · Web 30%"])
    }

    @Test func failedRefreshKeepsTimestampAndRemovesOldDataFromTicker() {
        var previous = QuotaParsing.claude(["five_hour": ["utilization": 40]], plan: "Max")
        previous.readAt = Date(timeIntervalSince1970: 1_000_000)
        let failure = ProviderSnapshot.problem(id: "claude", name: "Claude", tone: .failed, note: "Can't reach Claude.")
        let kept = failure.keepingLastReading(previous)
        #expect(kept.bars == previous.bars)
        #expect(kept.readAt == previous.readAt)
        #expect(kept.warning?.hasPrefix("Last reading at ") == true)
        #expect(!kept.isCurrent)
        #expect(MenuTicker.lines(from: [kept]).isEmpty)
        #expect(Pressure.hero(from: [kept]) == nil)
        #expect(failure.keepingLastReading(kept).readAt == previous.readAt)
    }

    @Test func signingOutClearsPreviousAccountQuota() {
        let previous = QuotaParsing.claude(["five_hour": ["utilization": 40]], plan: "Max")
        let missing = ProviderSnapshot.problem(id: "claude", name: "Claude", tone: .missing, note: "No session.")
        #expect(missing.keepingLastReading(previous) == missing)
    }

    @Test func successfulRefreshClearsStaleWarning() {
        var stale = QuotaParsing.claude(["five_hour": ["utilization": 40]], plan: "Max")
        stale.warning = "Last reading."
        let fresh = QuotaParsing.claude(["five_hour": ["utilization": 45]], plan: "Max")
        #expect(fresh.keepingLastReading(stale) == fresh)
        #expect(fresh.isCurrent)
    }

    @Test func geminiUsesRemainingFractionAndPrefersTheGeminiGroup() {
        let snapshot = QuotaParsing.gemini(
            parse(
                """
                {"groups":[
                  {"displayName":"Claude and GPT models","buckets":[
                    {"bucketId":"3p-weekly","window":"weekly","remainingFraction":0.4,"resetTime":"2026-11-04T02:45:25Z"},
                    {"bucketId":"3p-5h","window":"5h","remainingFraction":0.7,"resetTime":"2026-10-28T07:45:25Z"}
                  ]},
                  {"displayName":"Gemini models","buckets":[
                    {"bucketId":"gemini-weekly","window":"weekly","remainingFraction":0.2},
                    {"bucketId":"gemini-5h","window":"5h","remainingFraction":0.9}
                  ]}
                ]}
                """), plan: "Google AI Pro")
        #expect(snapshot.tone == .ready)
        #expect(snapshot.plan == "Google AI Pro")
        #expect(snapshot.bars.map(\.id) == ["session", "week", "claude:session", "claude:week"])
        #expect(snapshot.bars.map(\.label) == ["Session", "Week", "Claude & GPT 5h", "Claude & GPT week"])
        #expect(snapshot.bars.first?.usedPercent == 10)
        #expect(snapshot.headline == "90% left")
        #expect(MenuTicker.lines(from: [snapshot]) == ["Gemini 5h 90%", "Gemini wk 20%"])
    }

    @Test func geminiPromotesTheOnlyGroupWhenGeminiIsMissing() {
        let snapshot = QuotaParsing.gemini(
            parse(
                """
                {"groups":[{"displayName":"Claude and GPT models","buckets":[
                  {"bucketId":"3p-weekly","window":"weekly","remainingFraction":1},
                  {"bucketId":"3p-5h","window":"5h","remainingFraction":1}
                ]}]}
                """), plan: "Free")
        #expect(snapshot.bars.map(\.id) == ["session", "week"])
        #expect(snapshot.bars.map(\.usedPercent) == [0, 0])
        #expect(snapshot.bars.map(\.label) == ["Claude & GPT 5h", "Claude & GPT week"])
        #expect(snapshot.headline == "100% left")
        #expect(snapshot.plan == "Free")
        #expect(snapshot.note?.contains("no limit for Gemini models") == true)
        #expect(MenuTicker.lines(from: [snapshot]).isEmpty)
    }

    @Test func geminiFillsTheWeekFromPerModelQuotaWhenTheSummaryDropsIt() {
        let inThreeDays = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3 * 86_400))
        let summary = parse(
            """
            {"groups":[{"displayName":"Claude and GPT models","buckets":[
              {"bucketId":"3p-weekly","window":"weekly","remainingFraction":0.6},
              {"bucketId":"3p-5h","window":"5h","remainingFraction":1}
            ]}]}
            """)
        let models = parse(
            """
            {"buckets":[
              {"modelId":"claude-opus-5-5-high","remainingFraction":0.6,"resetTime":"2026-12-01T06:51:52Z"},
              {"modelId":"gemini-3-flash","remainingFraction":0.25,"resetTime":"\(inThreeDays)"},
              {"modelId":"gemini-2.5-flash","remainingFraction":0.1,"resetTime":"\(inThreeDays)"},
              {"modelId":"tab_flash_lite_preview","remainingFraction":0}
            ]}
            """)
        let snapshot = QuotaParsing.gemini(summary, plan: "Google AI Ultra", modelQuota: models)
        #expect(snapshot.bars.map(\.id) == ["week", "claude:session", "claude:week"])
        #expect(snapshot.bars.map(\.label) == ["Week", "Claude & GPT 5h", "Claude & GPT week"])
        #expect(snapshot.bars.first?.usedPercent == 90)
        #expect(snapshot.headline == "10% left")
        #expect(snapshot.note?.contains("no limit for Gemini") == false)
        #expect(MenuTicker.lines(from: [snapshot]) == ["Gemini wk 10%"])
    }

    @Test func geminiPerModelQuotaResettingWithinHoursIsTheFiveHourWindow() {
        let now = Date()
        func bucket(resetIn seconds: TimeInterval?) -> [String: Any] {
            var row: [String: Any] = ["modelId": "gemini-3-flash", "remainingFraction": 0.97]
            if let seconds { row["resetTime"] = ISO8601DateFormatter().string(from: now.addingTimeInterval(seconds)) }
            let group = QuotaParsing.geminiGroup(fromModelQuota: ["buckets": [row]], now: now)
            return (group?["buckets"] as? [[String: Any]])?.first ?? [:]
        }
        #expect(bucket(resetIn: 4.5 * 3_600)["window"] as? String == "5h")
        #expect(bucket(resetIn: 20 * 3_600)["window"] as? String == "daily")
        #expect(bucket(resetIn: 2.5 * 86_400)["window"] as? String == "weekly")
        #expect(bucket(resetIn: nil)["window"] as? String == "weekly")

        let summary = parse(
            """
            {"groups":[{"displayName":"Claude and GPT models","buckets":[
              {"bucketId":"3p-weekly","window":"weekly","remainingFraction":1},
              {"bucketId":"3p-5h","window":"5h","remainingFraction":1}
            ]}]}
            """)
        let soon = ISO8601DateFormatter().string(from: now.addingTimeInterval(4.5 * 3_600))
        let models = parse(
            #"{"buckets":[{"modelId":"gemini-3-flash","remainingFraction":0.97,"resetTime":"\#(soon)"}]}"#)
        let snapshot = QuotaParsing.gemini(summary, plan: "Google AI Ultra", modelQuota: models)
        #expect(snapshot.bars.map(\.label) == ["Session", "Claude & GPT 5h", "Claude & GPT week"])
        #expect(MenuTicker.lines(from: [snapshot]) == ["Gemini 5h 97%"])
    }

    @Test func agyUsagePrintBecomesAGeminiSummaryWithBothWindows() {
        let printed = parse(
            """
            {"status":"SUCCESS","response":"","command":{"name":"usage","data":{"groups":[
              {"name":"Gemini Models","buckets":[
                {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.98,"reset_time":"2099-12-08T06:04:16Z"},
                {"id":"gemini-5h","window":"5h","remaining_fraction":0.92,"reset_time":"2099-12-01T11:04:16Z"}]},
              {"name":"Claude and GPT models","buckets":[
                {"id":"3p-weekly","window":"weekly","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"},
                {"id":"3p-5h","window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}]}
            ]}}}
            """)
        let summary = try! #require(AgyUsage.summary(fromPrint: printed))
        #expect(QuotaParsing.hasGeminiGroup(summary))
        let snapshot = QuotaParsing.gemini(summary, plan: "Google AI Ultra")
        #expect(snapshot.bars.map(\.label) == ["Session", "Week", "Claude & GPT 5h", "Claude & GPT week"])
        #expect(snapshot.bars.prefix(2).map { Int($0.usedPercent.rounded()) } == [8, 2])
        #expect(snapshot.bars[2].detail == "")
        #expect(AgyUsage.summary(fromPrint: parse(#"{"status":"ERROR"}"#)) == nil)
        #expect(
            AgyUsage.summary(fromPrint: parse(#"{"status":"SUCCESS","command":{"name":"help","data":{}}}"#)) == nil)
    }

    @Test func geminiIgnoresPerModelQuotaWhenTheSummaryHasGemini() {
        let summary = parse(
            """
            {"groups":[{"displayName":"Gemini Models","buckets":[
              {"bucketId":"gemini-weekly","window":"weekly","remainingFraction":0.8}
            ]}]}
            """)
        let models = parse(#"{"buckets":[{"modelId":"gemini-3-flash","remainingFraction":0.1}]}"#)
        let snapshot = QuotaParsing.gemini(summary, plan: "Free", modelQuota: models)
        #expect(snapshot.bars.map(\.usedPercent) == [20])
        #expect(QuotaParsing.gemini(summary, plan: "Free", modelQuota: parse("{}")).bars.count == 1)
        #expect(QuotaParsing.geminiGroup(fromModelQuota: parse(#"{"buckets":[{"modelId":"claude-x"}]}"#)) == nil)
    }

    @Test func claudeCountsSavedLimitResetsByWhatTheyClear() {
        let soon = ISO8601DateFormatter().string(from: Date().addingTimeInterval(10 * 86_400 + 3_600))
        let later = ISO8601DateFormatter().string(from: Date().addingTimeInterval(90 * 86_400))
        let body = parse(
            """
            {"cedar_ember":{"eligible":true,"grants":[
              {"id":"a","label":"One full limit reset","resets_left":1,"clears":["seven_day","seven_day_overage_included"],
               "ends_at":"\(soon)"},
              {"id":"b","label":"Free limit reset","resets_left":1,"clears":["seven_day"],"ends_at":"\(later)"},
              {"id":"c","label":"New model launch: one Fable reset","resets_left":0,
               "clears":["seven_day_overage_included"]},
              {"id":"d","label":"One more Fable reset","resets_left":2,"clears":["seven_day_overage_included"],
               "ends_at":"\(later)"},
              {"id":"e","label":"Paused","resets_left":1,"paused":true,"clears":["seven_day"]}
            ]}}
            """)
        #expect(
            QuotaParsing.claudeSavedResetsLine(from: body)
                == "4 limit resets saved · 2 week, 2 Fable · first expires in 10 d")
        #expect(
            QuotaParsing.claudeSavedResetsLine(from: parse(#"{"cedar_ember":{"eligible":false,"grants":[]}}"#)) == nil)
        #expect(
            QuotaParsing.claudeSavedResetsLine(
                from: parse(#"{"cedar_ember":{"eligible":true,"grants":[{"resets_left":0,"clears":["seven_day"]}]}}"#))
                == nil)
        #expect(QuotaParsing.claudeSavedResetsLine(from: parse("{}")) == nil)
    }

    @Test func claudeCodeVersionPicksTheNewestRelease() {
        #expect(ClaudeCodeVersion.newest(in: ["2.1.330", "2.1.332", "2.0.99", "junk", "2.1"]) == "2.1.332")
        #expect(ClaudeCodeVersion.newest(in: ["10.0.0", "9.9.9"]) == "10.0.0")
        #expect(ClaudeCodeVersion.newest(in: []) == nil)
    }

    @Test func codexShowsSavedLimitResets() {
        #expect(
            QuotaParsing.codexResetLine(
                from: parse(#"{"rate_limit_reset_credits":{"available_count":2,"applicable_available_count":0}}"#))
                == "2 limit resets saved · none usable now")
        #expect(
            QuotaParsing.codexResetLine(
                from: parse(#"{"rate_limit_reset_credits":{"available_count":1,"applicable_available_count":1}}"#))
                == "1 limit reset saved · 1 usable now")
        #expect(QuotaParsing.codexResetLine(from: parse(#"{"rate_limit_reset_credits":{"available_count":0}}"#)) == nil)
        #expect(QuotaParsing.codexResetLine(from: parse(#"{"rate_limit_reset_credits":null}"#)) == nil)
    }

    @Test func geminiShowsBankedResets() {
        let summary = parse(
            """
            {"groups":[{"displayName":"Gemini Models","buckets":[
              {"bucketId":"gemini-weekly","window":"weekly","remainingFraction":0.1}
            ]}],
            "bankedResets":[
              {"resetId":"a"},
              {"resetId":"b","ineligibleReason":"BANKED_RESET_INELIGIBLE_REASON_USAGE_BELOW_THRESHOLD"}
            ]}
            """)
        #expect(QuotaParsing.gemini(summary, plan: "Ultra").lines == ["2 limit resets saved · 1 usable now"])
        #expect(QuotaParsing.geminiResetLine(from: parse(#"{"bankedResets":[]}"#)) == nil)
        #expect(QuotaParsing.geminiResetLine(from: parse("{}")) == nil)
        #expect(
            QuotaParsing.geminiResetLine(
                from: parse(
                    #"{"bankedResets":[{"ineligibleReason":"BANKED_RESET_INELIGIBLE_REASON_USAGE_BELOW_THRESHOLD"}]}"#))
                == "1 limit reset saved · not usable yet")
    }

    @Test func geminiSupportsDailyBucketAlongsideSessionAndWeek() {
        let snapshot = QuotaParsing.gemini(
            parse(
                """
                {"groups":[{"displayName":"Gemini Models","buckets":[
                  {"bucketId":"gemini-weekly","window":"weekly","remainingFraction":0.86},
                  {"bucketId":"gemini-daily","window":"daily","remainingFraction":0.75},
                  {"bucketId":"gemini-5h","window":"5h","remainingFraction":0.52}
                ]}]}
                """), plan: "Google AI Pro")
        #expect(snapshot.bars.map(\.id) == ["session", "day", "week"])
        #expect(snapshot.bars.map(\.label) == ["Session", "Day", "Week"])
        #expect(MenuTicker.lines(from: [snapshot]) == ["Gemini 5h 52%", "Gemini day 75%", "Gemini wk 86%"])
    }

    @Test func geminiUserAgentUsesFloorOrNewerInstalledVersion() {
        #expect(GeminiSession.userAgent(installedVersion: nil) == "antigravity/\(GeminiSession.minimumClientVersion)")
        #expect(
            GeminiSession.userAgent(installedVersion: "2.7.0") == "antigravity/\(GeminiSession.minimumClientVersion)")
        #expect(GeminiSession.userAgent(installedVersion: "2.30.1") == "antigravity/2.30.1")
        #expect(GeminiSession.userAgent(installedVersion: "3.0.0") == "antigravity/3.0.0")
        #expect(
            GeminiSession.userAgent(installedVersion: "not-a-version")
                == "antigravity/\(GeminiSession.minimumClientVersion)")
    }

    @Test(arguments: ["{}", "{\"groups\":[]}", "{\"groups\":[{\"buckets\":[{\"window\":\"5h\"}]}]}"])
    func geminiInvalidWindowsFailInsteadOfReportingFullQuota(json: String) {
        let snapshot = QuotaParsing.gemini(parse(json), plan: "Free")
        #expect(snapshot.tone == .failed)
        #expect(snapshot.bars.isEmpty)
        #expect(MenuTicker.lines(from: [snapshot]).isEmpty)
    }

    @Test func geminiPlanMapsGoogleAITiers() {
        #expect(Format.geminiPlan(tierID: "g1-pro-tier", name: "Google AI Pro") == "Google AI Pro")
        #expect(Format.geminiPlan(tierID: "g1-ultra-tier", name: "Google AI Ultra") == "Google AI Ultra")
        #expect(Format.geminiPlan(tierID: "free-tier", name: "Antigravity") == "Free")
        #expect(Format.geminiPlan(tierID: "standard-tier", name: "Antigravity") == "Standard")
        #expect(Format.geminiPlan(tierID: nil, name: nil) == "Gemini")
    }

    @Test func geminiPlanPrefersGoogleOnePaidTierOverAntigravityFree() {
        #expect(
            Format.geminiPlan(from: [
                "currentTier": ["id": "free-tier", "name": "Antigravity"],
                "paidTier": ["id": "g1-pro-tier", "name": "Google AI Pro"],
            ]) == "Google AI Pro")
        #expect(
            Format.geminiPlan(from: [
                "currentTier": ["id": "standard-tier", "name": "Antigravity"],
                "paidTier": ["id": "g1-ultra-tier", "name": "Google AI Ultra"],
            ]) == "Google AI Ultra")
        #expect(
            Format.geminiPlan(from: ["currentTier": ["id": "free-tier", "name": "Antigravity"]]) == "Free")
    }

    @Test func geminiOAuthClientIsThePublicAntigravityApp() {
        #expect(GeminiSession.oauthClientID.hasPrefix("1071006060591-"))
        #expect(GeminiSession.oauthClientID.hasSuffix(".apps.googleusercontent.com"))
        #expect(GeminiSession.oauthClientSecret.hasPrefix("GOCSPX-"))
        #expect(GeminiSession.oauthClientSecret.count == 35)
    }

    @Test func geminiSessionReadsGoKeyringJSON() {
        let json = """
            {"token":{"access_token":"ya29.example","refresh_token":"1//abc","expiry":"2026-10-28T00:00:00Z"},"auth_method":"consumer"}
            """
        let wrapped = Data("go-keyring-base64:".utf8) + Data(json.utf8).base64EncodedData()
        let credentials = GeminiSession.credentials(from: wrapped)
        #expect(credentials?.accessToken == "ya29.example")
        #expect(credentials?.refreshToken == "1//abc")
        #expect(credentials?.expiry != nil)
        #expect(GeminiSession.credentials(from: Data(json.utf8))?.accessToken == "ya29.example")
        #expect(GeminiSession.credentials(from: Data("{}".utf8)) == nil)
    }

    @Test func geminiSessionReadsAntigravityACPToken() {
        let json = """
            {"client_id":"client.apps.googleusercontent.com","client_secret":"shh","refresh_token":"1//acp",
             "token_uri":"https://oauth2.googleapis.com/token","scopes":["openid"],"project_id":"p"}
            """
        let credentials = GeminiSession.credentials(from: Data(json.utf8))
        #expect(credentials?.accessToken == "")
        #expect(credentials?.refreshToken == "1//acp")
        #expect(credentials?.clientID == "client.apps.googleusercontent.com")
        #expect(credentials?.clientSecret == "shh")
        #expect(credentials.map(GeminiSession.needsRefresh) == true)
        #expect(GeminiSession.credentials(from: Data(#"{"refresh_token":""}"#.utf8)) == nil)
    }

    @Test func networkCacheIsDisabledForUsageReads() {
        #expect(HTTP.session.configuration.urlCache == nil)
        #expect(HTTP.session.configuration.requestCachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
    }
}
