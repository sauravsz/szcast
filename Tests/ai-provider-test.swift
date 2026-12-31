import Foundation

@main
@MainActor
struct AIProviderTests {
    static var failures = 0
    static var passes = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if condition() {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    /// A wrong document shape must fail here rather than mid-conversation.
    static func requestBodiesCarryDocuments() {
        let pdf = AIDocument(
            data: Data("%PDF-1.4".utf8), mimeType: "application/pdf", name: "report.pdf")
        let image = AIImage(data: Data([0x89, 0x50]), mimeType: "image/png")
        let turn = AIRequest(
            messages: [
                AIMessage(role: .user, text: "summarise", images: [image], documents: [pdf])
            ])

        let anthropic = AIRequestBody.make(
            turn,
            configuration: AIHTTPConfiguration(
                provider: .anthropic, baseURL: URL(string: "https://api.anthropic.com")!,
                model: "claude"))
        let blocks =
            (anthropic["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]] ?? []
        expect(
            blocks.map { $0["type"] as? String } == ["image", "document", "text"],
            "Anthropic takes image then document, with the text block last")
        let source =
            blocks.first { $0["type"] as? String == "document" }?["source"]
            as? [String: Any]
        expect(
            source?["type"] as? String == "base64"
                && source?["media_type"] as? String == "application/pdf",
            "as a base64 document source naming its media type")
        expect(
            (source?["data"] as? String)?.contains("\n") == false,
            "whose base64 carries no newlines")

        let openAI = AIRequestBody.make(
            turn,
            configuration: AIHTTPConfiguration(
                provider: .openAICompatible, baseURL: URL(string: "https://api.openai.com/v1")!,
                model: "gpt"))
        let parts =
            (openAI["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]] ?? []
        expect(
            parts.map { $0["type"] as? String } == ["text", "image_url", "file"],
            "OpenAI keeps its text part first and appends the file part")
        let file = parts.first { $0["type"] as? String == "file" }?["file"] as? [String: Any]
        expect(
            file?["filename"] as? String == "report.pdf",
            "the file part names the document")
        expect(
            (file?["file_data"] as? String)?.hasPrefix("data:application/pdf;base64,") == true,
            "and carries it as a data URL")

        // A turn that is only a document must not collapse to the plain-string fast path.
        let documentOnly = AIRequestBody.make(
            AIRequest(messages: [AIMessage(role: .user, text: "", documents: [pdf])]),
            configuration: AIHTTPConfiguration(
                provider: .openAICompatible, baseURL: URL(string: "https://api.openai.com/v1")!,
                model: "gpt"))
        expect(
            ((documentOnly["messages"] as? [[String: Any]])?.first?["content"]
                as? [[String: Any]])?.count == 1,
            "a document-only turn still sends, as content parts")
    }

    static func main() async throws {
        if CommandLine.arguments.contains("mcp") {
            print("[]")
            return
        }
        if CommandLine.arguments.last == "app-server" {
            try codexPeer()
            return
        }
        providerPresetsResolveEndpoints()
        modelCatalogBuildsProviderRequests()
        requestHeadersAreValidated()
        modelCatalogDecodesProviderResponses()
        modelCatalogSearchesWithoutRenderingEverything()
        exactMatchNamesOnlyAWholeModel()
        endpointPolicyRejectsUnsafeRemoteURLs()
        storedKeysDoNotFollowARetargetedConnection()
        savingAConnectionDecidesItsKey()
        sseFramesSurviveSplits()
        openAIAndAnthropicStreamsDecode()
        capturedStreamsDecodeHoweverTheyArrive()
        thinkTagStreamsDecodeHoweverTheyArrive()
        brokenStreamsFailLoudly()
        refusalsShowTheProvidersOwnWords()
        brandsResolveFromModelIDs()
        requestBodiesCarryDocuments()
        codexProtocolFramesRoundTrip()
        try await codexQueuedWritesRetire()
        try await codexStopDropsQueuedWrites()
        installedCLIStreamsDecode()
        settingsPersistAndRepairSelections()
        installedModelLoadingPreferencePersists()
        shownModelsFilterThePicker()
        switchedOffRoutesLeaveTheDefault()
        installedOverridesPersistAndResolve()
        aFailedKeychainReadIsNeverSavedOver()
        aLaunchInheritsTheReadersVariablesNotszcastsOwn()
        subscriptionSelectionsReconcile()
        onDeviceSelectionsRoundTripAndLead()
        toolCatalogsAndTurnsEncodePerProvider()
        toolArgumentsSurviveArrivingInFragments()
        parallelCallsWithoutIndicesKeepTheirOwnArgumentsAndSignatures()
        ambiguousToolCallFragmentsEndTheStream()
        geminiThoughtSignaturesRoundTrip()
        toolCapabilitiesFollowTheRoute()
        aGatewayOffersNoneAsItsReasoningEffort()
        declaredLevelsNeverOutliveTheirDestination()
        vendorsTakeTheirOwnDeclaredLevels()
        groqConnectionsAvoidGatewayThinkingAndInvalidEfforts()
        modelDisplayNamesPersistAndPreserveModelID()
        piCatalogAndStreamDecode()

        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    static func piCatalogAndStreamDecode() {
        let catalogOutput = """
            provider      model                 context  max-out  thinking  images
            antigravity   gemini-helium         1.0M     65.5K    yes       yes
            omni          auto/cheap            1.0M     65.5K    no        no
            """
        let models = InstalledAIModel.piCatalog(catalogOutput)
        expect(models.count == 2, "piCatalog parses table rows skipping header")
        expect(models[0].id == "antigravity/gemini-helium" && models[0].acceptsImages && !models[0].efforts.isEmpty,
               "piCatalog captures thinking and image capabilities")
        expect(models[1].id == "omni/auto/cheap" && !models[1].acceptsImages && models[1].efforts.isEmpty,
               "piCatalog omits efforts for non-thinking models")

        let delta = Data(#"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"hello"}}"#.utf8)
        let deltaFrame = InstalledAIStreamDecoder.decode(delta, kind: .pi)
        expect(deltaFrame.events == [.text("hello")], "pi stream decodes text_delta")

        let end = Data(#"{"type":"agent_end"}"#.utf8)
        let endFrame = InstalledAIStreamDecoder.decode(end, kind: .pi)
        expect(endFrame.completed, "pi stream marks agent_end completed")

        let err = Data(#"{"type":"message_end","message":{"stopReason":"error","errorMessage":"boom"}}"#.utf8)
        let errFrame = InstalledAIStreamDecoder.decode(err, kind: .pi)
        expect(errFrame.error == "boom", "pi stream surfaces errorMessage on failed turn")
    }

    static func modelDisplayNamesPersistAndPreserveModelID() {
        let suiteName = "ai-display-name-test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var connection = AIConnection(
            name: "Groq",
            provider: .groq,
            models: ["openai/gpt-oss-120b", "qwen/qwen3.8-27b"]
        )
        connection.setDisplayName("  GPT OSS 120B  ", for: "openai/gpt-oss-120b")
        connection.setDisplayName("qwen/qwen3.8-27b", for: "qwen/qwen3.8-27b")

        expect(
            connection.displayName(for: "openai/gpt-oss-120b") == "GPT OSS 120B",
            "custom display name trims whitespace and overrides model card/picker display"
        )
        expect(
            connection.displayName(for: "qwen/qwen3.8-27b") == "qwen/qwen3.8-27b",
            "display name equal to raw model ID falls back without storing redundant alias"
        )
        expect(
            connection.models == ["openai/gpt-oss-120b", "qwen/qwen3.8-27b"],
            "underlying API model IDs remain completely unchanged"
        )

        let store = AISettingsStore(defaults: defaults)
        store.save(connection)
        let saved = store.connection(id: connection.id)
        expect(
            saved?.displayName(for: "openai/gpt-oss-120b") == "GPT OSS 120B",
            "AISettingsStore persists custom model display names across saves"
        )

        if var updated = saved {
            updated.models.removeAll { $0 == "openai/gpt-oss-120b" }
            store.save(updated)
            expect(
                store.connection(id: connection.id)?.modelDisplayNames == nil,
                "pruning removed model drops its stale display name entry"
            )
        }
    }

    /// Both providers stream a call's arguments in pieces; a half-parsed call would be uncallable.
    static func toolArgumentsSurviveArrivingInFragments() {
        for index in [#""index":0,"#, ""] {
            var openAI = AIStreamDecoder(shape: .openAICompatible)
            let openAIData = Data(
                """
                data: {"choices":[{"delta":{"tool_calls":[{\(index)"id":"call_1",\
                "function":{"name":"fs__read","arguments":"{\\"pa"}}]}}]}

                data: {"choices":[{"delta":{"tool_calls":[{\(index)"function":{"arguments":"th\\":\\"/tmp\\"}"}}]}}]}

                data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

                data: [DONE]

                """.utf8)
            var events = (try? openAI.feed(openAIData)) ?? []
            events += (try? openAI.finish()) ?? []
            expect(
                events.contains(
                    .toolCallRequested(
                        AIToolCall(id: "call_1", name: "fs__read", arguments: #"{"path":"/tmp"}"#))),
                "OpenAI fragments reassemble into one whole call before it leaves the decoder (index: \(index))")
            expect(events.last == .finished, "and the stream still terminates (index: \(index))")
        }

        var anthropic = AIStreamDecoder(shape: .anthropic)
        let anthropicData = Data(
            """
            data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_1","name":"fs__read"}}

            data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\\"path"}}

            data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"\\":\\"/tmp\\"}"}}

            data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":9}}

            """.utf8)
        var anthropicEvents = (try? anthropic.feed(anthropicData)) ?? []
        anthropicEvents += (try? anthropic.finish()) ?? []
        expect(
            anthropicEvents.contains(
                .toolCallRequested(
                    AIToolCall(id: "toolu_1", name: "fs__read", arguments: #"{"path":"/tmp"}"#))),
            "an Anthropic tool_use block reassembles the same way")
        expect(
            !anthropicEvents.contains(.finished),
            "a tool turn ends without message_stop, so the loop decides whether the turn is over")

        var plain = AIStreamDecoder(shape: .openAICompatible)
        let none = (try? plain.feed(Data("data: [DONE]\n\n".utf8))) ?? []
        expect(
            none == [.finished],
            "a turn that called nothing emits no tool event at all")
    }

    static func parallelCallsWithoutIndicesKeepTheirOwnArgumentsAndSignatures() {
        var decoder = AIStreamDecoder(shape: .openAICompatible)
        let stream = Data(
            """
            data: {"choices":[{"delta":{"tool_calls":[{"id":"c1",\
            "function":{"name":"web__fetch","arguments":"{\\"url\\":"},\
            "extra_content":{"google":{"thought_signature":"sig=="}}},\
            {"id":"c2","function":{"name":"web__fetch","arguments":"{\\"url\\":\\"two\\"}"}}]}}]}

            data: {"choices":[{"delta":{"tool_calls":[{"id":"c3",\
            "function":{"name":"web__search","arguments":"{\\"query\\":\\"today\\"}"}}]}}]}

            data: {"choices":[{"delta":{"tool_calls":[{"id":"c1","function":{"arguments":"\\"one\\"}"}}]}}]}

            data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

            data: [DONE]

            """.utf8)
        var events = (try? decoder.feed(stream)) ?? []
        events += (try? decoder.finish()) ?? []
        let calls = [
            AIToolCall(id: "c1", name: "web__fetch", arguments: #"{"url":"one"}"#, thoughtSignature: "sig=="),
            AIToolCall(id: "c2", name: "web__fetch", arguments: #"{"url":"two"}"#),
            AIToolCall(id: "c3", name: "web__search", arguments: #"{"query":"today"}"#)
        ]
        expect(
            events == calls.map(AIStreamEvent.toolCallRequested) + [.finished],
            "parallel calls without indices keep their own arguments and signatures")
    }

    static func ambiguousToolCallFragmentsEndTheStream() {
        let fragments = [
            #"{"function":{"arguments":"{}"}}"#,
            #"{"index":0,"id":"c2","function":{"arguments":"{}"}}"#,
            #"{"index":1,"id":"c3","function":{"arguments":"{}"}}"#
        ]
        for fragment in fragments {
            var decoder = AIStreamDecoder(shape: .openAICompatible)
            let stream = Data(
                """
                data: {"choices":[{"delta":{"tool_calls":[{"id":"c1","function":{"name":"web__fetch"}},\
                {"id":"c2","function":{"name":"web__fetch"}}]}}]}

                data: {"choices":[{"delta":{"tool_calls":[\(fragment)]}}]}

                data: [DONE]

                """.utf8)
            var thrown: Error?
            do { _ = try decoder.feed(stream) } catch { thrown = error }
            expect(
                thrown as? AIProviderError == .malformedResponse && decoder.isTerminal,
                "ambiguous tool call fragment ends the stream: \(fragment)")
        }
    }

    /// Gemini 3 400s on the follow-up turn if a call's signature doesn't come back unchanged.
    static func geminiThoughtSignaturesRoundTrip() {
        var decoder = AIStreamDecoder(shape: .openAICompatible)
        let data = Data(
            """
            data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1",\
            "function":{"name":"exa__search","arguments":"{}"},\
            "extra_content":{"google":{"thought_signature":"sig=="}}},\
            {"index":1,"id":"c2","function":{"name":"exa__fetch","arguments":"{}"}}]}}]}

            data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

            data: [DONE]

            """.utf8)
        var events = (try? decoder.feed(data)) ?? []
        events += (try? decoder.finish()) ?? []
        let calls = events.compactMap { event -> AIToolCall? in
            if case .toolCallRequested(let call) = event { return call }
            return nil
        }
        expect(
            calls.first?.thoughtSignature == "sig==",
            "the signature Gemini attaches to a call survives decoding")
        expect(
            calls.count == 2 && calls.last?.thoughtSignature == nil,
            "and a parallel call that arrived without one stays without one")

        let body = AIRequestBody.make(
            AIRequest(messages: [
                AIMessage(role: .user, text: "search"),
                AIMessage(role: .assistant, text: "", toolCalls: calls)
            ]),
            configuration: AIHTTPConfiguration(
                provider: .gemini,
                baseURL: URL(string: "https://generativelanguage.googleapis.com/v1beta/openai")!,
                model: "gemini-3.5-flash-lite"))
        let encoded =
            (body["messages"] as? [[String: Any]])?
            .first { $0["tool_calls"] != nil }?["tool_calls"] as? [[String: Any]] ?? []
        let google =
            (encoded.first?["extra_content"] as? [String: Any])?["google"] as? [String: Any]
        expect(
            google?["thought_signature"] as? String == "sig==",
            "and goes back on the assistant turn exactly as it arrived")
        expect(
            encoded.count == 2 && encoded.last?["extra_content"] == nil,
            "while a call with no signature sends no extra_content at all")
    }

    /// Only a route that can actually run one is ever offered a tool.
    static func toolCapabilitiesFollowTheRoute() {
        let connection = AIConnection(provider: .anthropic, models: ["claude"])
        expect(
            connection.capabilities(for: "claude").tools,
            "both HTTP shapes speak tool calling natively")
        expect(
            !AIModelCapabilities.appleIntelligence.tools,
            "the on-device model reaches nothing, so it is offered nothing to reach with")
        expect(
            !AIModelCapabilities.chatGPT.tools,
            "and the hosted ChatGPT route declines tools by design")
        expect(
            !AIModelCapabilities.codex.tools && !AIModelCapabilities.claudeCommand.tools,
            "CLI routes no longer expose MCP tools")
        expect(!AIModelCapabilities.none.tools, "an unconfigured route offers nothing either")

        expect(
            AIRequest(messages: []).tools.isEmpty,
            "a request carries no tools unless a caller put them there")
    }

    /// Every provider 400s on a call without its result, or a result without its call.
    static func toolCatalogsAndTurnsEncodePerProvider() {
        let tool = AITool(
            name: "fs__read", description: "Reads a file.",
            parameters: .object(["type": .string("object")]), origin: "Files", title: "read")
        let call = AIToolCall(id: "c1", name: "fs__read", arguments: #"{"path":"/tmp"}"#)
        let turn = AIRequest(
            messages: [
                AIMessage(role: .user, text: "read it"),
                AIMessage(role: .assistant, text: "", toolCalls: [call]),
                AIMessage(
                    role: .tool, text: "",
                    toolResult: AIToolResult(callID: "c1", content: "hi", isError: false)),
                AIMessage(
                    role: .tool, text: "",
                    toolResult: AIToolResult(callID: "c2", content: "no", isError: true))
            ],
            tools: [tool])

        let openAI = AIRequestBody.make(
            turn,
            configuration: AIHTTPConfiguration(
                provider: .openAICompatible, baseURL: URL(string: "https://api.openai.com/v1")!,
                model: "gpt-5"))
        let catalog = (openAI["tools"] as? [[String: Any]])?.first
        expect(
            catalog?["type"] as? String == "function",
            "OpenAI takes a tool wrapped as a function")
        expect(
            (catalog?["function"] as? [String: Any])?["parameters"] is [String: Any],
            "and the server's own schema is handed through as the parameters, unrewritten")
        let openAIMessages = openAI["messages"] as? [[String: Any]] ?? []
        let assistant = openAIMessages.first { $0["tool_calls"] != nil }
        expect(
            ((assistant?["tool_calls"] as? [[String: Any]])?.first?["id"] as? String) == "c1",
            "the assistant turn keeps the id its result has to quote")
        let results = openAIMessages.filter { $0["role"] as? String == "tool" }
        expect(results.count == 2, "each result is its own tool turn")
        expect(
            results.first?["tool_call_id"] as? String == "c1",
            "addressed by the call it answers")

        let anthropic = AIRequestBody.make(
            turn,
            configuration: AIHTTPConfiguration(
                provider: .anthropic, baseURL: URL(string: "https://api.anthropic.com")!,
                model: "claude"))
        let anthropicTool = (anthropic["tools"] as? [[String: Any]])?.first
        expect(
            anthropicTool?["input_schema"] != nil && anthropicTool?["type"] == nil,
            "Anthropic names the same schema input_schema and takes no wrapper")
        let anthropicMessages = anthropic["messages"] as? [[String: Any]] ?? []
        let use =
            (anthropicMessages.first { $0["role"] as? String == "assistant" }?["content"]
            as? [[String: Any]])?.first
        expect(use?["type"] as? String == "tool_use", "a call is a content block, not a field")
        expect(
            (use?["input"] as? [String: Any])?["path"] as? String == "/tmp",
            "and its arguments are parsed back into the object Anthropic expects")
        let resultBlocks =
            anthropicMessages.last?["content"] as? [[String: Any]] ?? []
        expect(
            anthropicMessages.last?["role"] as? String == "user",
            "Anthropic takes results as a user turn")
        expect(
            resultBlocks.count == 2,
            "and a run of them arrives as one turn, because two would be rejected")
        expect(
            resultBlocks.last?["is_error"] as? Bool == true,
            "a tool's own failure stays marked so the model can work around it")

        let plain = AIRequestBody.make(
            AIRequest(messages: [AIMessage(role: .user, text: "hi")]),
            configuration: AIHTTPConfiguration(
                provider: .openAI, baseURL: URL(string: "https://api.openai.com/v1")!,
                model: "gpt-5"))
        expect(plain["tools"] == nil, "a turn with no tools sends no tools key at all")

        let router = AIRequestBody.make(
            AIRequest(messages: [AIMessage(role: .user, text: "hi")]),
            configuration: AIHTTPConfiguration(
                provider: .openRouter, baseURL: URL(string: "https://openrouter.ai/api/v1")!,
                model: "openai/gpt-5", effort: "low"))
        expect(
            (router["reasoning"] as? [String: String])?["effort"] == "low",
            "OpenRouter receives the reasoning effort its catalog offered")
    }

    /// A body that named the default would 400 on every endpoint without a thinking mode.
    static func aGatewayOffersNoneAsItsReasoningEffort() {
        let gateway = AIConnection(
            provider: .openAI, baseURL: "https://gateway.example/v1", models: ["m"])
        expect(
            gateway.reasoningOptions(for: "m")?.efforts == ["default", "none"],
            "a preset pointed away from its own API offers the one effort a gateway can honour")
        expect(
            gateway.reasoningOptions(for: "m")?.resolvedEffort(nil) == "default",
            "and reasoning stays on until the reader picks None")
        expect(
            AIConnection(provider: .openAI, models: ["m"]).reasoningOptions(for: "m") == nil,
            "a preset on its own API offers none, because a vendor rejects what it does not define")
        expect(
            AIConnection(provider: .anthropic, baseURL: "https://gateway.example", models: ["m"])
                .reasoningOptions(for: "m") == nil,
            "the Anthropic shape never takes the gateway's thinking switch")

        let catalogued = AIConnection(
            id: UUID(), provider: .openRouter, baseURL: "https://gateway.example", models: ["m"],
            reasoningOptions: ["m": .init(efforts: ["high", "low"], defaultEffort: "high")])
        expect(
            catalogued.reasoningOptions(for: "m")?.efforts == ["high", "low"],
            "a published catalog always wins over the synthesized switch")

        let turn = AIRequest(messages: [AIMessage(role: .user, text: "hi")])
        let url = URL(string: "https://gateway.example/v1")!
        let on = AIRequestBody.make(
            turn,
            configuration: AIHTTPConfiguration(provider: .openAI, baseURL: url, model: "m"))
        expect(on["thinking"] == nil, "reasoning left alone sends no key at all")

        let off = AIRequestBody.make(
            turn,
            configuration: AIHTTPConfiguration(
                provider: .openAI, baseURL: url, model: "m", effort: "none",
                disablesThinking: true))
        expect(
            (off["thinking"] as? [String: String])?["type"] == "disabled",
            "None asks the endpoint to answer directly")
        expect(off["reasoning_effort"] == nil, "None sends no effort field beside it")

        var declared = AIConnection(
            provider: .openAI, baseURL: "https://gateway.example/v1", models: ["m"])
        declared.declareLevels(["high", "low", "bogus"], for: "m")
        expect(
            declared.reasoningOptions(for: "m")?.efforts == ["default", "low", "high", "none"],
            "declared levels sit in ladder order between Default and None, and strangers drop")
        expect(
            declared.reasoningOptions(for: "m")?.resolvedEffort(nil) == "default",
            "a declaration leaves reasoning alone until the reader picks a level")
        expect(declared.declaredLevels(for: "m") == ["low", "high"], "the declaration reads back")
        declared.declareLevels([], for: "m")
        expect(
            declared.reasoningOptions(for: "m")?.efforts == ["default", "none"],
            "clearing it returns to the Default/None pair")

        let level = AIRequestBody.make(
            turn,
            configuration: AIHTTPConfiguration(
                provider: .openAI, baseURL: url, model: "m", effort: "low"))
        expect(
            level["reasoning_effort"] as? String == "low",
            "a declared level goes out as OpenAI's own reasoning_effort")
        expect(level["reasoning"] == nil, "and not as OpenRouter's reasoning object")
        let unset = AIRequestBody.make(
            turn,
            configuration: AIHTTPConfiguration(
                provider: .openAI, baseURL: url, model: "m", effort: "default"))
        expect(unset["reasoning_effort"] == nil, "Default still sends no field")
    }

    static func declaredLevelsNeverOutliveTheirDestination() {
        var gateway = AIConnection(
            provider: .openAI, baseURL: "https://gateway.example/v1", models: ["m"])
        gateway.declareLevels(["low", "high"], for: "m")
        expect(gateway.offeredEffort("high", for: "m") == "high", "a declared level is sent")
        expect(gateway.offeredEffort(nil, for: "m") == nil, "no saved effort sends none")

        gateway.declareLevels(["low"], for: "m")
        expect(
            gateway.offeredEffort("high", for: "m") == nil,
            "a chat still holding an unticked level stops sending it")

        var vendor = gateway
        vendor.baseURL = AIProviderKind.openAI.defaultBaseURL
        vendor.dropDeclaredLevels()
        expect(
            vendor.reasoningOptions(for: "m") == nil,
            "levels declared for a gateway are not offered once the URL is the vendor's own")
        expect(vendor.offeredEffort("low", for: "m") == nil, "nor sent to the vendor")

        let openRouter = AIConnection(
            id: UUID(), provider: .openRouter, models: ["m"],
            reasoningOptions: ["m": .init(efforts: ["high", "low"], defaultEffort: "high")])
        expect(
            openRouter.offeredEffort("high", for: "m") == "high",
            "OpenRouter's own catalog still reaches its default URL")
        expect(
            openRouter.offeredEffort("xhigh", for: "m") == nil,
            "a level its catalog dropped is not sent")
        expect(
            AIConnection(provider: .openAI, models: ["m"]).offeredEffort("high", for: "m") == nil,
            "an old OpenRouter effort left on a vendor connection is not sent")

        var retargeted = gateway
        retargeted.dropDeclaredLevels()
        expect(
            retargeted.reasoningOptions == nil,
            "levels declared for one gateway are dropped when the URL moves")
        var movedOpenRouter = openRouter
        movedOpenRouter.dropDeclaredLevels()
        expect(
            movedOpenRouter.reasoningOptions == openRouter.reasoningOptions,
            "OpenRouter's catalog is no declaration, so a moved URL keeps it")

        expect(gateway.takesDeclaredLevels, "a gateway takes declared levels")
        expect(vendor.takesDeclaredLevels, "and so does a vendor's own URL")
        expect(
            !AIConnection(provider: .openRouter, baseURL: "https://proxy.example/v1")
                .takesDeclaredLevels,
            "OpenRouter at any URL does not, because its catalog names the levels")
    }

    static func vendorsTakeTheirOwnDeclaredLevels() {
        var openAI = AIConnection(provider: .openAI, models: ["m"])
        openAI.declareLevels(["max", "none", "low", "xhigh", "bogus"], for: "m")
        expect(
            openAI.reasoningOptions(for: "m")?.efforts == ["default", "low", "xhigh", "max", "none"],
            "OpenAI takes its whole ladder, with None only once declared")
        var anthropic = AIConnection(provider: .anthropic, models: ["m"])
        anthropic.declareLevels(["minimal", "none", "low", "max"], for: "m")
        expect(
            anthropic.reasoningOptions(for: "m")?.efforts == ["default", "low", "max"],
            "Anthropic has no minimal effort and no None")
        var gemini = AIConnection(provider: .gemini, models: ["m"])
        gemini.declareLevels(["xhigh", "high", "none"], for: "m")
        expect(
            gemini.reasoningOptions(for: "m")?.efforts == ["default", "high", "none"],
            "Gemini stops at high and may declare None")
        expect(gemini.offeredEffort("none", for: "m") == "none", "a declared None is sent")

        let turn = AIRequest(messages: [AIMessage(role: .user, text: "hi")])
        func body(_ provider: AIProviderKind, effort: String?) -> [String: Any] {
            AIRequestBody.make(
                turn,
                configuration: AIHTTPConfiguration(
                    provider: provider, baseURL: URL(string: provider.defaultBaseURL)!,
                    model: "m", effort: effort))
        }
        expect(
            (body(.openAI, effort: "high")["reasoning"] as? [String: String])?["effort"] == "high",
            "Responses carries the effort in its reasoning object")
        expect(
            (body(.anthropic, effort: "max")["output_config"] as? [String: String])?["effort"]
                == "max",
            "Anthropic carries it in output_config")
        let geminiNone = body(.gemini, effort: "none")
        expect(
            geminiNone["reasoning_effort"] as? String == "none" && geminiNone["thinking"] == nil,
            "a vendor's None is its own reasoning_effort, never the gateway switch")
        expect(
            body(.openAI, effort: "default")["reasoning"] == nil
                && body(.anthropic, effort: "default")["output_config"] == nil
                && body(.gemini, effort: "default")["reasoning_effort"] == nil,
            "Default sends no field on any vendor")

        let catalog = Data(
            """
            {"data":[
                {"id":"claude-a","display_name":"Claude A","max_tokens":128000,"capabilities":{
                    "effort":{"supported":true,"max":{"supported":true},
                              "low":{"supported":true},"xhigh":{"supported":false}}}},
                {"id":"claude-b","capabilities":{"effort":{"supported":false}}}
            ]}
            """.utf8)
        let models = try? AIModelDiscovery.decode(catalog, shape: .openAI)
        expect(
            models?.first?.reasoningOptions?.efforts == ["low", "max"],
            "Anthropic's catalog names each model's supported efforts in ladder order")
        expect(
            models?.last?.reasoningOptions?.efforts == [],
            "a model without effort support names none")
        expect(
            models?.map(\.maxOutputTokens) == [128_000, nil],
            "and each model's output ceiling where it states one")

        var saved = AIConnection(provider: .anthropic, models: ["claude-a", "claude-b", "claude-c"])
        saved.declareLevels(["high"], for: "claude-c")
        saved.adoptCatalog(
            (models ?? [])
                + [
                    .init(
                        id: "claude-c", name: "C",
                        reasoningOptions: .init(efforts: ["low"], defaultEffort: nil))
                ])
        expect(
            saved.declaredLevels(for: "claude-a") == ["low", "max"],
            "a model saved before its catalog was read takes the catalog's levels")
        expect(saved.reasoningOptions?["claude-b"] == nil, "a model with no effort support takes none")
        expect(saved.declaredLevels(for: "claude-c") == ["high"], "a reader's own declaration stays")
        expect(saved.outputLimits == ["claude-a": 128_000], "only a stated ceiling is stored")

        let url = URL(string: AIProviderKind.anthropic.defaultBaseURL)!
        let known = AIRequestBody.make(
            turn,
            configuration: AIHTTPConfiguration(
                provider: .anthropic, baseURL: url, model: "claude-a", maxOutputTokens: 128_000))
        expect(known["max_tokens"] as? Int == 128_000, "a known model may answer up to its ceiling")
        let unknown = AIRequestBody.make(
            turn, configuration: AIHTTPConfiguration(provider: .anthropic, baseURL: url, model: "x"))
        expect(
            unknown["max_tokens"] as? Int == AIRequest.defaultMaxOutputTokens,
            "an unknown one keeps the cap every Claude model accepts")
    }

    static func providerPresetsResolveEndpoints() {
        let expected: [(AIProviderKind, String)] = [
            (.openAI, "https://api.openai.com/v1/responses"),
            (.anthropic, "https://api.anthropic.com/v1/messages"),
            (.gemini, "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"),
            (.openRouter, "https://openrouter.ai/api/v1/chat/completions"),
            (.groq, "https://api.groq.com/openai/v1/chat/completions"),
            (.commandCode, "https://api.commandcode.ai/provider/v1/chat/completions"),
            (.ollama, "http://localhost:11434/v1/chat/completions"),
            (.openAICompatible, "https://api.openai.com/v1/chat/completions")
        ]
        expect(
            AIProviderKind.uiSelectableCases.contains(.groq)
                && !AIProviderKind.uiSelectableCases.contains(.commandCode)
                && !AIProviderKind.uiSelectableCases.contains(.anthropic)
                && !AIProviderKind.uiSelectableCases.contains(.openRouter),
            "UI BYOK presets expose Groq while hiding Anthropic, OpenRouter, and Command Code")
        for (provider, endpoint) in expected {
            let configuration = AIHTTPConfiguration(
                provider: provider,
                baseURL: URL(string: provider.defaultBaseURL)!,
                model: "model")
            expect(
                configuration.endpointURL.absoluteString == endpoint,
                "\(provider.title) resolves its documented streaming endpoint")
        }
        let explicit = AIHTTPConfiguration(
            provider: .openAICompatible,
            baseURL: URL(string: "https://example.com/chat/completions")!,
            model: "model")
        expect(
            explicit.endpointURL.absoluteString == "https://example.com/chat/completions",
            "an explicit completion endpoint is not appended twice")
    }

    static func groqConnectionsAvoidGatewayThinkingAndInvalidEfforts() {
        let groqCompat = AIConnection(
            name: "Groq",
            provider: .openAICompatible,
            baseURL: AIProviderKind.groq.defaultBaseURL,
            models: ["openai/gpt-oss-120b", "qwen/qwen3.8-27b"]
        )
        expect(groqCompat.isGroqEndpoint, "api.groq.com under openAICompatible is recognized as Groq")
        expect(groqCompat.matchesGroqConnection, "matchesGroqConnection catches direct Groq URL")
        expect(
            !groqCompat.takesThinkingField,
            "direct Groq endpoints never send Anthropic/OpenRouter gateway thinking fields")

        let groqURL = URL(string: AIProviderKind.groq.defaultBaseURL)!
        let turn = AIRequest(messages: [AIMessage(role: .user, text: "hi")])

        let gptMinimal = AIRequestBody.make(
            turn,
            configuration: AIHTTPConfiguration(
                provider: .openAICompatible, baseURL: groqURL,
                model: "openai/gpt-oss-120b", effort: "minimal"))
        expect(
            gptMinimal["reasoning_effort"] as? String == "low" && gptMinimal["thinking"] == nil,
            "gpt-oss on Groq clamps minimal effort to low and omits thinking")

        let gptNone = AIRequestBody.make(
            turn,
            configuration: AIHTTPConfiguration(
                provider: .openAICompatible, baseURL: groqURL,
                model: "openai/gpt-oss-120b", effort: "none", disablesThinking: true))
        expect(
            gptNone["reasoning_effort"] == nil && gptNone["thinking"] == nil,
            "gpt-oss on Groq omits none effort and never emits unsupported thinking field")

        let qwenNone = AIRequestBody.make(
            turn,
            configuration: AIHTTPConfiguration(
                provider: .openAICompatible, baseURL: groqURL,
                model: "qwen/qwen3.8-27b", effort: "none"))
        expect(
            qwenNone["reasoning_effort"] as? String == "none" && qwenNone["thinking"] == nil,
            "qwen3 on Groq keeps reasoning_effort none cleanly without thinking")

        expect(
            AIConnection.groqCleanupReasoningEffort(for: "qwen/qwen3.8-27b") == "none"
                && AIConnection.groqCleanupReasoningEffort(for: "Qwen/Qwen3-32B") == "none"
                && AIConnection.groqCleanupReasoningEffort(for: "openai/gpt-oss-120b") == "low"
                && AIConnection.groqCleanupReasoningEffort(for: "OPENAI/GPT-OSS-20B") == "low"
                && AIConnection.groqCleanupReasoningEffort(for: "llama-3.3-70b-versatile") == nil,
            "shared Groq cleanup reasoning helper maps qwen3 to none, gpt-oss to low, and unknown to nil")

        let cleanupTurn = AIRequest(
            messages: [AIMessage(role: .user, text: "hi")],
            temperature: 0,
            timeoutInterval: 15,
            explicitMaxOutputTokens: 1_024,
            prefersLowLatencyReasoning: true
        )
        let qwenCleanup = AIRequestBody.make(
            cleanupTurn,
            configuration: AIHTTPConfiguration(
                provider: .openAICompatible, baseURL: groqURL,
                model: "qwen/qwen3.8-27b", effort: "default"))
        expect(
            qwenCleanup["reasoning_effort"] as? String == "none"
                && qwenCleanup["temperature"] as? Double == 0
                && qwenCleanup["max_tokens"] as? Int == 1_024
                && qwenCleanup["thinking"] == nil,
            "low-latency cleanup on Groq emits none for qwen3 plus temperature and max_tokens")

        let gptOssCleanup = AIRequestBody.make(
            cleanupTurn,
            configuration: AIHTTPConfiguration(
                provider: .openAICompatible, baseURL: groqURL,
                model: "openai/gpt-oss-120b", effort: nil))
        expect(
            gptOssCleanup["reasoning_effort"] as? String == "low"
                && gptOssCleanup["temperature"] as? Double == 0
                && gptOssCleanup["max_tokens"] as? Int == 1_024,
            "low-latency cleanup on Groq emits low for gpt-oss when effort is unset")

        let llamaCleanup = AIRequestBody.make(
            cleanupTurn,
            configuration: AIHTTPConfiguration(
                provider: .openAICompatible, baseURL: groqURL,
                model: "llama-3.3-70b-versatile", effort: "default"))
        expect(
            llamaCleanup["reasoning_effort"] == nil
                && llamaCleanup["temperature"] as? Double == 0
                && llamaCleanup["max_tokens"] as? Int == 1_024,
            "low-latency cleanup on Groq omits reasoning_effort for unknown models")

        let explicitEffortCleanup = AIRequestBody.make(
            cleanupTurn,
            configuration: AIHTTPConfiguration(
                provider: .openAICompatible, baseURL: groqURL,
                model: "qwen/qwen3.8-27b", effort: "high"))
        expect(
            explicitEffortCleanup["reasoning_effort"] as? String == "none",
            "cleanup forces none for qwen3 on Groq even when chat effort was high")

        let gptOssHighCleanup = AIRequestBody.make(
            cleanupTurn,
            configuration: AIHTTPConfiguration(
                provider: .openAICompatible, baseURL: groqURL,
                model: "openai/gpt-oss-120b", effort: "high"))
        expect(
            gptOssHighCleanup["reasoning_effort"] as? String == "low",
            "cleanup clamps gpt-oss on Groq to low (none returns HTTP 400) even when chat effort was high")

        let disabledThinkingCleanup = AIRequestBody.make(
            cleanupTurn,
            configuration: AIHTTPConfiguration(
                provider: .openAICompatible, baseURL: groqURL,
                model: "qwen/qwen3.8-27b", effort: "default", disablesThinking: true))
        expect(
            disabledThinkingCleanup["reasoning_effort"] == nil,
            "low-latency cleanup does not emit reasoning_effort when disablesThinking is true")

        let nonGroqQwenCleanup = AIRequestBody.make(
            cleanupTurn,
            configuration: AIHTTPConfiguration(
                provider: .openAICompatible,
                baseURL: URL(string: "https://gateway.example/v1")!,
                model: "qwen/qwen3.8-27b", effort: "high"))
        expect(
            nonGroqQwenCleanup["reasoning_effort"] as? String == "none"
                && nonGroqQwenCleanup["temperature"] as? Double == 0
                && nonGroqQwenCleanup["max_tokens"] as? Int == 1_024
                && nonGroqQwenCleanup["thinking"] == nil,
            "low-latency cleanup sends none for qwen3 on OpenAI-compatible gateways")

        let nonGroqGpt4oCleanup = AIRequestBody.make(
            cleanupTurn,
            configuration: AIHTTPConfiguration(
                provider: .openAICompatible,
                baseURL: URL(string: "https://gateway.example/v1")!,
                model: "gpt-4o-mini", effort: "default"))
        expect(
            nonGroqGpt4oCleanup["reasoning_effort"] == nil,
            "low-latency cleanup omits reasoning_effort for non-reasoning gpt-4o-mini on gateways")

        let declaredNoneGateway = AIRequestBody.make(
            cleanupTurn,
            configuration: AIHTTPConfiguration(
                provider: .openAICompatible,
                baseURL: URL(string: "https://gateway.example/v1")!,
                model: "custom-model", effort: "high",
                knownReasoningEfforts: ["default", "low", "none"]))
        expect(
            declaredNoneGateway["reasoning_effort"] as? String == "none",
            "low-latency cleanup sends none when gateway model declares none")

        let declaredNoNoneGateway = AIRequestBody.make(
            cleanupTurn,
            configuration: AIHTTPConfiguration(
                provider: .openAICompatible,
                baseURL: URL(string: "https://gateway.example/v1")!,
                model: "qwen/qwen3-32b", effort: "high",
                knownReasoningEfforts: ["default", "low"]))
        expect(
            declaredNoNoneGateway["reasoning_effort"] == nil,
            "low-latency cleanup omits reasoning_effort when declared efforts exclude none")

        let gatewayDisabledThinkingCleanup = AIRequestBody.make(
            cleanupTurn,
            configuration: AIHTTPConfiguration(
                provider: .openAICompatible,
                baseURL: URL(string: "https://gateway.example/v1")!,
                model: "qwen/qwen3.8-27b", effort: "none", disablesThinking: true))
        expect(
            gatewayDisabledThinkingCleanup["reasoning_effort"] == nil
                && (gatewayDisabledThinkingCleanup["thinking"] as? [String: String])?["type"] == "disabled",
            "gateway cleanup keeps thinking disabled without duplicating reasoning_effort")

        let openAIURL = URL(string: AIProviderKind.openAI.defaultBaseURL)!
        for model in ["gpt-5.1", "gpt-5.2-2025-12-11", "gpt-5.4"] {
            let body = AIRequestBody.make(
                cleanupTurn,
                configuration: AIHTTPConfiguration(
                    provider: .openAI, baseURL: openAIURL, model: model, effort: "high"))
            expect(
                (body["reasoning"] as? [String: String])?["effort"] == "none",
                "OpenAI Responses cleanup forces reasoning.effort=none for \(model)")
        }
        for model in ["gpt-5", "gpt-5-mini", "gpt-5.2-pro", "gpt-5.1-codex", "gpt-4o-mini", "o3-mini", "o4-mini"] {
            let body = AIRequestBody.make(
                cleanupTurn,
                configuration: AIHTTPConfiguration(
                    provider: .openAI, baseURL: openAIURL, model: model, effort: "high"))
            expect(
                body["reasoning"] == nil,
                "OpenAI Responses cleanup omits reasoning for \(model) to avoid HTTP 400")
        }

        let openRouterURL = URL(string: AIProviderKind.openRouter.defaultBaseURL)!
        let orSupported = AIRequestBody.make(
            cleanupTurn,
            configuration: AIHTTPConfiguration(
                provider: .openRouter, baseURL: openRouterURL,
                model: "anthropic/claude-sonnet-4", effort: "high",
                knownReasoningEfforts: ["low", "medium", "high", "none"]))
        expect(
            (orSupported["reasoning"] as? [String: String])?["effort"] == "none",
            "OpenRouter cleanup forces reasoning.effort=none when catalog supports none")

        let orMandatory = AIRequestBody.make(
            cleanupTurn,
            configuration: AIHTTPConfiguration(
                provider: .openRouter, baseURL: openRouterURL,
                model: "openai/gpt-oss-120b", effort: "high",
                knownReasoningEfforts: ["low", "medium", "high"]))
        expect(
            orMandatory["reasoning"] == nil,
            "OpenRouter cleanup omits reasoning on mandatory-reasoning catalog models")

        let orUnlistedQwen = AIRequestBody.make(
            cleanupTurn,
            configuration: AIHTTPConfiguration(
                provider: .openRouter, baseURL: openRouterURL,
                model: "qwen/qwen3-32b", effort: "high"))
        let orUnlistedGptOss = AIRequestBody.make(
            cleanupTurn,
            configuration: AIHTTPConfiguration(
                provider: .openRouter, baseURL: openRouterURL,
                model: "openai/gpt-oss-120b", effort: "high"))
        expect(
            (orUnlistedQwen["reasoning"] as? [String: String])?["effort"] == "none"
                && orUnlistedGptOss["reasoning"] == nil,
            "OpenRouter cleanup without catalog sends none only for known-safe models")

        let ollamaURL = URL(string: AIProviderKind.ollama.defaultBaseURL)!
        let ollamaQwen = AIRequestBody.make(
            cleanupTurn,
            configuration: AIHTTPConfiguration(
                provider: .ollama, baseURL: ollamaURL, model: "qwen3:8b", effort: "high"))
        let ollamaLlama = AIRequestBody.make(
            cleanupTurn,
            configuration: AIHTTPConfiguration(
                provider: .ollama, baseURL: ollamaURL, model: "llama3.2", effort: nil))
        expect(
            ollamaQwen["reasoning_effort"] as? String == "none"
                && ollamaLlama["reasoning_effort"] == nil
                && AIConnection.ollamaCleanupReasoningEffort(for: "deepseek-r1:14b") == "none"
                && AIConnection.ollamaCleanupReasoningEffort(for: "qwq:32b") == "none"
                && AIConnection.ollamaCleanupReasoningEffort(for: "llama3.2") == nil,
            "Ollama cleanup sends none for thinking-capable families and omits for non-thinking models")

        let geminiURL = URL(string: AIProviderKind.gemini.defaultBaseURL)!
        for model in ["gemini-2.5-flash", "gemini-2.5-pro", "gemini-3-flash"] {
            let body = AIRequestBody.make(
                cleanupTurn,
                configuration: AIHTTPConfiguration(
                    provider: .gemini, baseURL: geminiURL, model: model, effort: "high",
                    knownReasoningEfforts: ["default", "low", "high", "none"]))
            expect(
                body["reasoning_effort"] == nil && body["thinking"] == nil,
                "Gemini cleanup stays clean with no reasoning/thinking fields for \(model)")
        }

        let anthropicURL = URL(string: AIProviderKind.anthropic.defaultBaseURL)!
        let anthropicCleanup = AIRequestBody.make(
            cleanupTurn,
            configuration: AIHTTPConfiguration(
                provider: .anthropic, baseURL: anthropicURL,
                model: "claude-sonnet-4-6", effort: "high"))
        expect(
            anthropicCleanup["output_config"] == nil && anthropicCleanup["thinking"] == nil,
            "Anthropic cleanup stays clean with no output_config or thinking fields")

        let defaultChatBody = AIRequestBody.make(
            turn,
            configuration: AIHTTPConfiguration(
                provider: .openAICompatible, baseURL: groqURL,
                model: "qwen/qwen3.8-27b", effort: "default"))
        let defaultChatJSON = try? JSONSerialization.data(
            withJSONObject: defaultChatBody, options: [.sortedKeys])
        let baselineChatJSON = try? JSONSerialization.data(
            withJSONObject: [
                "messages": [["content": "hi", "role": "user"]],
                "model": "qwen/qwen3.8-27b",
                "stream": true
            ] as [String: Any],
            options: [.sortedKeys])
        expect(
            defaultChatJSON == baselineChatJSON
                && defaultChatBody["temperature"] == nil
                && defaultChatBody["max_tokens"] == nil
                && defaultChatBody["reasoning_effort"] == nil,
            "normal AI chat request body stays byte-identical with no cleanup keys added")

        let continued = cleanupTurn.continuing(with: [AIMessage(role: .user, text: "next")], tools: [])
        expect(
            continued.temperature == 0
                && continued.timeoutInterval == 15
                && continued.explicitMaxOutputTokens == 1_024
                && continued.prefersLowLatencyReasoning,
            "continuing preserves low-latency request overrides")
    }

    static func modelCatalogBuildsProviderRequests() {
        let expected: [(AIProviderKind, String)] = [
            (.openAI, "https://api.openai.com/v1/models"),
            (.anthropic, "https://api.anthropic.com/v1/models?limit=1000"),
            (.gemini, "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000"),
            (.openRouter, "https://openrouter.ai/api/v1/models/user"),
            (.groq, "https://api.groq.com/openai/v1/models"),
            (.commandCode, "https://api.commandcode.ai/provider/v1/models"),
            (.ollama, "http://localhost:11434/v1/models"),
            (.openAICompatible, "https://api.openai.com/v1/models")
        ]
        for (provider, endpoint) in expected {
            let query = try? AIModelDiscovery.query(
                provider: provider, baseURL: URL(string: provider.defaultBaseURL)!,
                apiKey: "secret", appTitle: "szcast")
            expect(
                query?.request.url?.absoluteString == endpoint,
                "\(provider.title) resolves its model catalog endpoint")
        }

        let anthropic = try? AIModelDiscovery.query(
            provider: .anthropic, baseURL: URL(string: "https://api.anthropic.com")!,
            apiKey: "secret", appTitle: "szcast"
        ).request
        expect(
            anthropic?.value(forHTTPHeaderField: "x-api-key") == "secret",
            "Anthropic model discovery uses x-api-key authentication")
        let gemini = try? AIModelDiscovery.query(
            provider: .gemini, baseURL: URL(string: AIProviderKind.gemini.defaultBaseURL)!,
            apiKey: "secret", appTitle: "szcast"
        ).request
        expect(
            gemini?.value(forHTTPHeaderField: "x-goog-api-key") == "secret",
            "Gemini model discovery uses native API-key authentication")
        let openAI = try? AIModelDiscovery.query(
            provider: .openAI, baseURL: URL(string: AIProviderKind.openAI.defaultBaseURL)!,
            apiKey: "secret", appTitle: "szcast"
        ).request
        expect(
            openAI?.value(forHTTPHeaderField: "Authorization") == "Bearer secret",
            "OpenAI-compatible discovery uses bearer authentication")
        let local = try? AIModelDiscovery.query(
            provider: .openAICompatible, baseURL: URL(string: "http://localhost:11434/")!,
            apiKey: "", appTitle: "szcast"
        ).request
        expect(
            local?.url?.absoluteString == "http://localhost:11434/models",
            "a root endpoint appends one model path separator")
        let headerOnly = try? AIModelDiscovery.query(
            provider: .anthropic, baseURL: URL(string: "https://gateway.example.com")!,
            apiKey: "", appTitle: "szcast",
            headers: ["anthropic-version": "2024-01-01", "X-Tenant": "acme"]
        ).request
        expect(
            headerOnly?.value(forHTTPHeaderField: "x-api-key") == nil,
            "an empty key sends no credential header")
        expect(
            headerOnly?.value(forHTTPHeaderField: "Anthropic-Version") == "2024-01-01"
                && headerOnly?.value(forHTTPHeaderField: "x-tenant") == "acme",
            "custom headers are sent and replace a default of the same name in any case")
    }

    static func requestHeadersAreValidated() {
        typealias Headers = AIRequestHeaders
        expect(
            (try? Headers.validated([
                (" X-Tenant ", " acme\n"), ("", " "), ("Authorization", "Bearer\ttoken")
            ])) == ["X-Tenant": "acme", "Authorization": "Bearer\ttoken"],
            "names and values are trimmed, a blank row is dropped and a tab is kept")
        expect(
            (try? Headers.validated([("", "value")])) == nil
                && (try? Headers.validated([("X Tenant", "acme")])) == nil,
            "a missing name or one outside the HTTP token set is refused")
        expect(
            (try? Headers.validated([("X-Tenant", "a"), ("x-tenant", "b")])) == nil,
            "a name repeated in another case is refused")
        expect(
            (try? Headers.validated([("X-Tenant", "a\r\nX-Injected: b")])) == nil,
            "a value cannot carry a line break into another header")
    }

    static func modelCatalogDecodesProviderResponses() {
        let openAI = Data(
            """
            {"data":[
                {"id":"model-a"},
                {"id":"model-b","name":"Model B",
                 "architecture":{"input_modalities":["text","image"]},
                 "reasoning":{"supported_efforts":["high","medium","low"],
                              "default_effort":"medium"}},
                {"id":"model-a"}
            ]}
            """.utf8)
        let openAIModels = try? AIModelDiscovery.decode(openAI, shape: .openAI)
        expect(
            openAIModels == [
                .init(id: "model-a", name: "model-a"),
                .init(
                    id: "model-b", name: "Model B", inputModalities: ["text", "image"],
                    reasoningOptions: .init(
                        efforts: ["high", "medium", "low"], defaultEffort: "medium"))
            ],
            "OpenAI-compatible model lists are named and deduplicated")
        expect(
            openAIModels?.map(\.acceptsImages) == [nil, true],
            "only a catalog that lists modalities says whether a model takes images")
        expect(
            openAIModels?.last?.reasoningOptions?.resolvedEffort(nil) == "medium",
            "OpenRouter reasoning metadata keeps the model's advertised default")

        let gateway = Data(
            """
            {"data":[
                {"id":"model-c","name":"Model C","reasoning":true,
                 "architecture":{"input_modalities":["text","image"]}},
                {"id":"model-d","reasoning":"high"},
                {"id":"model-e","reasoning":{"supported_efforts":["low"],"default_effort":"low"}}
            ]}
            """.utf8)
        let gatewayModels = try? AIModelDiscovery.decode(gateway, shape: .openAI)
        expect(
            gatewayModels == [
                .init(id: "model-c", name: "Model C", inputModalities: ["text", "image"]),
                .init(id: "model-d", name: "model-d"),
                .init(
                    id: "model-e", name: "model-e",
                    reasoningOptions: .init(efforts: ["low"], defaultEffort: "low"))
            ],
            "a reasoning field that is not an object is ignored, and the catalog still loads")

        let router = AIConnection(
            provider: .openRouter, models: ["model-a", "model-b"], visionModels: ["model-b"])
        expect(
            !router.capabilities(for: "model-a").images
                && router.capabilities(for: "model-b").images
                && router.capabilities(for: "model-a").webSearch,
            "OpenRouter gates images by the catalog and searches for every model")
        let direct = AIConnection(provider: .openAI, models: ["model-a"])
        expect(
            direct.capabilities(for: "model-a").images
                && !direct.capabilities(for: "model-a").webSearch,
            "a vendor API takes images and has no search switch")

        let gemini = Data(
            """
            {"models":[
                {"name":"models/genie-4"},
                {"name":"models/gemini-chat","displayName":"Gemini Chat",\
                 "supportedGenerationMethods":["generateContent"]},
                {"name":"models/unknown","supportedGenerationMethods":null},
                {"name":"models/gemini-embed","displayName":"Gemini Embed",\
                 "supportedGenerationMethods":["embedContent"]}
            ]}
            """.utf8)
        let geminiModels = try? AIModelDiscovery.decode(gemini, shape: .gemini)
        expect(
            geminiModels == [.init(id: "gemini-chat", name: "Gemini Chat")],
            "Gemini discovery keeps generation models and strips the resource prefix")

        let commandCode = Data(
            """
            {"data":[
                {"id":"gpt-6-astra","supported_endpoints":["/chat/completions","/responses"]},
                {"id":"claude-sonnet-4-6","supported_endpoints":["/messages"]}
            ]}
            """.utf8)
        let commandCodeModels = try? AIModelDiscovery.decode(commandCode, shape: .openAI)
        expect(
            commandCodeModels?.map(\.supportsChatCompletions) == [true, false],
            "Command Code discovery preserves supported_endpoints compatibility for filtering")
    }

    static func modelCatalogSearchesWithoutRenderingEverything() {
        let models = [
            AIModelDiscovery.Model(id: "openai/gpt-small", name: "GPT Small"),
            AIModelDiscovery.Model(id: "anthropic/claude", name: "Claude"),
            AIModelDiscovery.Model(id: "openai/gpt-large", name: "GPT Large"),
            AIModelDiscovery.Model(id: "google/gemini", name: "Gemini")
        ]
        let loaded = ModelDiscoveryState.loaded(models)
        let selected: Set<String> = ["openai/gpt-small", "manual-id"]
        expect(
            loaded.presentation(query: "  ", excluding: selected).footer == .available(3),
            "model footer tracks available count when browsing")
        expect(
            loaded.presentation(query: "gpt", excluding: selected).footer == .filtered(1, of: 3),
            "model footer tracks filtered match count against available count")
        expect(
            loaded.presentation(query: "other", excluding: selected).footer == .filtered(0, of: 3),
            "model footer shows zero matches when nothing fits")
        let all = Set(models.map(\.id))
        expect(
            loaded.presentation(query: "", excluding: all).footer == .allAdded
                && loaded.presentation(query: "alias", excluding: all).footer == .allAdded
                && !loaded.allowsManualEntry,
            "model footer reports all added even when filtering a non-empty catalog")
        expect(
            loaded.presentation(query: "", excluding: all.subtracting(["google/gemini"])).footer
                == .available(1),
            "model footer updates when one catalog model remains unselected")

        let manualCases: [(ModelDiscoveryState, Bool)] = [
            (.waitingForKey, false),
            (.loading, false),
            (.failed("Rejected", allowsManualEntry: false), false),
            (.failed("Unsupported", allowsManualEntry: true), true),
            (.loaded([]), true)
        ]
        for (state, allowed) in manualCases {
            let presentation = state.presentation(query: "gpt", excluding: [])
            expect(
                state.allowsManualEntry == allowed
                    && presentation.results == nil
                    && presentation.footer == (allowed ? .manualEntry : nil),
                "manual entry hint appears only with the manual entry field")
        }

        let catalog = (0..<53).map { AIModelDiscovery.Model(id: "gemini-\($0)", name: "Gemini") }
        for query in ["", "  ", "gemini"] {
            let results = AIModelDiscovery.search(catalog, query: query, excluding: ["gemini-1"])
            expect(
                results.availableCount == 52
                    && results.matches == catalog.filter { $0.id != "gemini-1" },
                "browsing and search include every unselected match for \(query.debugDescription)")
        }

        expect(
            AIModelDiscovery.search(models, query: "openai").matches.map(\.id)
                == ["openai/gpt-small", "openai/gpt-large"],
            "a provider name finds its models in provider order")
        expect(
            AIModelDiscovery.search(models, query: "GPT Large").matches.first?.id
                == "openai/gpt-large",
            "an exact display-name match ranks first")
        let found = AIModelDiscovery.search(
            models, query: " gpt ", excluding: ["openai/gpt-small", "manual-id"])
        expect(
            found.availableCount == 3
                && found.query == "gpt"
                && found.matches.map(\.id) == ["openai/gpt-large"],
            "search counts only unselected catalog entries before filtering")
    }

    static func exactMatchNamesOnlyAWholeModel() {
        let models = [
            AIModelDiscovery.Model(id: "gpt-5.4-mini", name: "GPT-5.4 Mini"),
            AIModelDiscovery.Model(id: "claude-sonnet-4-20250514", name: "Claude Sonnet 4")
        ]
        expect(
            AIModelDiscovery.exactMatch(models, query: " GPT-5.4-MINI ")?.id == "gpt-5.4-mini",
            "an exact ID matches regardless of case and surrounding spaces")
        expect(
            AIModelDiscovery.exactMatch(models, query: "claude sonnet 4")?.id
                == "claude-sonnet-4-20250514",
            "a display name resolves to its model ID")
        expect(
            AIModelDiscovery.exactMatch(models, query: "gpt-5") == nil,
            "a short ID that a listed ID contains is not an exact match")
        expect(
            AIModelDiscovery.exactMatch(models, query: "  ") == nil,
            "a blank query matches nothing")
        let aliased = [
            AIModelDiscovery.Model(id: "gateway-default", name: "gpt-5"),
            AIModelDiscovery.Model(id: "gpt-5", name: "GPT-5")
        ]
        expect(
            AIModelDiscovery.exactMatch(aliased, query: "gpt-5")?.id == "gpt-5",
            "an exact ID wins over an earlier model whose display name matches")
    }

    static func endpointPolicyRejectsUnsafeRemoteURLs() {
        expect(
            (try? AIEndpointPolicy.validate("https://example.com/v1")) != nil,
            "remote HTTPS endpoints are accepted")
        expect(
            (try? AIEndpointPolicy.validate("http://localhost:11434/v1")) != nil,
            "local HTTP endpoints are accepted")
        expect(
            (try? AIEndpointPolicy.validate("http://127.0.0.1:1234/v1")) != nil,
            "IPv4 loopback endpoints are accepted")
        expect(
            (try? AIEndpointPolicy.validate("http://example.com/v1")) == nil,
            "remote plaintext endpoints are rejected")
        expect(
            (try? AIEndpointPolicy.validate("not a url")) == nil,
            "malformed endpoints are rejected")
        expect(
            (try? AIEndpointPolicy.validate("ftp://localhost/v1")) == nil,
            "a loopback host does not excuse a scheme the transport cannot speak")
        expect(
            (try? AIEndpointPolicy.validate("file:///etc/hosts")) == nil,
            "file URLs are not a provider")
    }

    static func storedKeysDoNotFollowARetargetedConnection() {
        var saved = AIConnection()
        saved.provider = .openAI
        saved.baseURL = "https://api.openai.com/v1"
        expect(
            AIEndpointPolicy.sameDestination(saved, saved),
            "an untouched connection still points where its key was issued")

        var switchedProvider = saved
        switchedProvider.provider = .anthropic
        expect(
            !AIEndpointPolicy.sameDestination(switchedProvider, saved),
            "a new provider is a new destination, so the OpenAI key must not go to Anthropic")

        var switchedURL = saved
        switchedURL.baseURL = "https://gateway.example.com/v1"
        expect(
            !AIEndpointPolicy.sameDestination(switchedURL, saved),
            "a retyped base URL is a new destination, whatever the provider preset still says")

        var renamed = saved
        renamed.name = "Work key"
        renamed.models = ["gpt-5.4-mini"]
        expect(
            AIEndpointPolicy.sameDestination(renamed, saved),
            "editing a label or the model list is not a retarget and keeps the saved key")
    }

    static func savingAConnectionDecidesItsKey() {
        var remote = AIConnection()
        remote.provider = .openAI
        remote.baseURL = "https://api.openai.com/v1"
        var local = remote
        local.baseURL = "http://localhost:11434/v1"
        var moved = remote
        moved.baseURL = "https://gateway.example.com/v1"
        typealias Policy = AIConnectionKeyPolicy

        expect(
            Policy.resolve(
                enteredKey: "  sk-new \n", connection: remote, saved: nil, hasStoredKey: false,
                hasHeaders: false)
                == .store("sk-new"),
            "a typed key is stored trimmed")
        expect(
            Policy.resolve(
                enteredKey: "sk-new", connection: moved, saved: remote, hasStoredKey: true, hasHeaders: false)
                == .store("sk-new"),
            "a retarget that brings its own key replaces the old one")
        expect(
            Policy.resolve(
                enteredKey: " ", connection: moved, saved: remote, hasStoredKey: true, hasHeaders: false)
                == .reject("Enter an API key for this endpoint — the saved key stays with the old one."),
            "a remote retarget without a key is refused, so the old key never reaches the new host")
        expect(
            Policy.resolve(
                enteredKey: "", connection: local, saved: remote, hasStoredKey: true, hasHeaders: false)
                == .removeStored,
            "a retarget to loopback drops the key issued for the remote endpoint")
        expect(
            Policy.resolve(
                enteredKey: "", connection: remote, saved: nil, hasStoredKey: false, hasHeaders: false)
                == .reject("Enter an API key for this remote provider."),
            "a new remote connection needs a key")
        expect(
            Policy.resolve(
                enteredKey: "", connection: local, saved: nil, hasStoredKey: false, hasHeaders: false)
                == .keep,
            "a loopback endpoint saves without a key")
        expect(
            Policy.resolve(
                enteredKey: "", connection: remote, saved: remote, hasStoredKey: true, hasHeaders: false)
                == .keep,
            "an unchanged endpoint keeps its saved key")
        expect(
            Policy.resolve(
                enteredKey: "", connection: moved, saved: remote, hasStoredKey: false, hasHeaders: false)
                == .reject("Enter an API key for this remote provider."),
            "with no saved key there is nothing to retarget, only a missing key")
        expect(
            Policy.resolve(
                enteredKey: "", connection: remote, saved: nil, hasStoredKey: false, hasHeaders: true)
                == .keep,
            "request headers can authenticate a remote endpoint without a key")
        expect(
            Policy.resolve(
                enteredKey: "", connection: moved, saved: remote, hasStoredKey: true, hasHeaders: true)
                == .removeStored,
            "a retarget authenticated by headers drops the old key rather than carry it over")
    }

    static func sseFramesSurviveSplits() {
        var parser = SSEParser()
        expect(parser.feed(Data("data: hel".utf8)).isEmpty, "a partial SSE frame waits")
        expect(
            parser.feed(Data("lo\n\ndata: world\r\n\r\n".utf8)) == ["hello", "world"],
            "split LF and CRLF frames are reassembled")
        expect(
            parser.feed(Data(": keepalive\n\ndata: final".utf8)).isEmpty,
            "comments are ignored and a final unterminated frame waits")
        expect(parser.finish() == ["final"], "finish flushes the final frame")
    }

    static func openAIAndAnthropicStreamsDecode() {
        var openAI = AIStreamDecoder(shape: .openAICompatible)
        let openAIData = Data(
            """
            data: {"choices":[{"delta":{"reasoning":"working"}}]}

            data: {"choices":[{"delta":{"content":"Hello"}}]}

            data: {"choices":[],"usage":{"prompt_tokens":3,"completion_tokens":2}}

            data: [DONE]

            """.utf8)
        var events = (try? openAI.feed(openAIData)) ?? []
        events += (try? openAI.finish()) ?? []
        expect(events.contains(.thinking), "reasoning is surfaced as state, not answer text")
        expect(events.contains(.reasoning("working")), "and its text reaches the reasoning fold")
        expect(events.contains(.text("Hello")), "OpenAI-compatible text is decoded")
        expect(
            events.contains(.usage(AIUsage(inputTokens: 3, outputTokens: 2))),
            "OpenAI-compatible usage is decoded")
        expect(events.last == .finished, "the OpenAI done marker terminates the stream")

        var anthropic = AIStreamDecoder(shape: .anthropic)
        let anthropicData = Data(
            """
            data: {"type":"message_start","message":{"usage":{"input_tokens":4}}}

            data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"Hmm"}}

            data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"Hi"}}

            data: {"type":"message_delta","usage":{"output_tokens":1}}

            data: {"type":"message_stop"}

            """.utf8)
        var anthropicEvents = (try? anthropic.feed(anthropicData)) ?? []
        anthropicEvents += (try? anthropic.finish()) ?? []
        expect(anthropicEvents.contains(.text("Hi")), "Anthropic text is decoded")
        expect(
            anthropicEvents.contains(.reasoning("Hmm")) && !anthropicEvents.contains(.text("Hmm")),
            "Anthropic thinking is reasoning, never answer text")
        expect(
            anthropicEvents.contains(.usage(AIUsage(inputTokens: 4, outputTokens: 1))),
            "Anthropic usage accumulates across events")
        expect(anthropicEvents.last == .finished, "Anthropic message_stop terminates the stream")
    }

    /// Real OpenRouter captures, with the reasoning ones proving thought never leaks into text.
    static func capturedStreamsDecodeHoweverTheyArrive() {
        let captures: [(file: String, text: String?, reasons: Bool)] = [
            ("openrouter-plain", "1, 2, 3.", false),
            ("openrouter-gemma", nil, false),
            ("openrouter-nemotron-reasoning", nil, true),
            ("openrouter-cohere-reasoning", nil, true)
        ]
        for capture in captures {
            guard let data = FileManager.default.contents(atPath: "Tests/ai-fixtures/\(capture.file).txt")
            else {
                expect(false, "\(capture.file) fixture is readable")
                continue
            }
            let whole = decodeAll(data, slice: data.count)
            let sliced = decodeAll(data, slice: 7)
            expect(whole == sliced, "\(capture.file) decodes the same in 7-byte slices")
            let text = whole.compactMap { event -> String? in
                if case .text(let text) = event { return text }
                return nil
            }.joined()
            if let expected = capture.text {
                expect(text == expected, "\(capture.file) yields exactly its answer text")
            } else {
                expect(!text.isEmpty, "\(capture.file) yields answer text")
            }
            expect(
                whole.contains(.thinking) == capture.reasons,
                "\(capture.file) surfaces thinking only when the model reasoned")
            expect(whole.last == .finished, "\(capture.file) ends on the done marker")
            expect(
                whole.contains {
                    if case .usage(let usage) = $0 { return usage.totalTokens != nil } else { return false }
                },
                "\(capture.file) reports final usage")
        }
    }

    static func thinkTagStreamsDecodeHoweverTheyArrive() {
        guard let data = FileManager.default.contents(atPath: "Tests/ai-fixtures/openai-think-tags.txt")
        else {
            expect(false, "think tags: fixture is readable")
            return
        }
        let whole = decodeAll(data, slice: data.count)
        expect(whole == decodeAll(data, slice: 7), "think tags: fixture survives 7-byte slices")
        expect(reasoningText(whole) == "Plan carefully.", "think tags: fixture reasoning is exact")
        expect(answerText(whole) == "The answer.", "think tags: fixture answer is exact")
        expect(whole.contains(.thinking), "think tags: fixture surfaces thinking")
        expect(
            whole.suffix(2) == [.usage(AIUsage(inputTokens: 5, outputTokens: 9)), .finished],
            "think tags: fixture keeps usage before completion")

        let content = Array("<think>reason</think>\n\nanswer")
        for first in 0...content.count {
            for second in first...content.count {
                let fragments = [
                    String(content[..<first]), String(content[first..<second]),
                    String(content[second...])
                ]
                let events = decodeContent(fragments)
                expect(
                    reasoningText(events) == "reason" && answerText(events) == "answer",
                    "think tags: content splits \(first),\(second) preserve reasoning and answer")
            }
        }
        let characters = decodeContent(content.map(String.init))
        expect(
            reasoningText(characters) == "reason" && answerText(characters) == "answer",
            "think tags: one character per delta preserves reasoning and answer")
        let spaced = decodeContent([" \n", "<think> ", "\n", "reason \n</thi", "nk>\n", "\t", "answer", " \n"]
        )
        expect(
            reasoningText(spaced) == " \nreason \n" && answerText(spaced) == "answer \n",
            "think tags: only leading tag space and the answer separator are removed")
        expect(
            decodeContent(["<think>r</think>answer"])
                == [.thinking, .reasoning("r"), .text("answer"), .finished],
            "think tags: a single delta emits reasoning before answer text")
        for literal in [
            "<div>x</div>", "<thinking>…", "\n\nHello", "Hello <think>x</think> world",
            "Hello<think>x</think> world", "</think>answer"
        ] {
            let events = decodeContent(literal.map(String.init))
            expect(
                answerText(events) == literal && !events.contains(.thinking),
                "think tags: literal content stays verbatim: \(literal.debugDescription)")
        }
        for content in ["<think></think>", "<think> \n\t</think>"] {
            expect(
                decodeContent(content.map(String.init)) == [.finished],
                "think tags: empty or whitespace-only reasoning emits nothing")
        }
        let secondBlock = decodeContent(["<think>r</think>", "answer <think>literal</think> world"])
        expect(
            answerText(secondBlock) == "answer <think>literal</think> world",
            "think tags: recognition never resumes after the first block")
        for done in [true, false] {
            let unclosed = decodeContent(["<think>reason</thi"], done: done)
            expect(
                reasoningText(unclosed) == "reason</thi" && answerText(unclosed).isEmpty,
                "think tags: unclosed reasoning flushes at \(done ? "DONE" : "EOF")")
            expect(
                answerText(decodeContent(["<thi"], done: done)) == "<thi",
                "think tags: undecided content flushes at \(done ? "DONE" : "EOF")")
        }
        var decoder = AIStreamDecoder(shape: .openAICompatible)
        _ = try? decoder.feed(contentFrame("<thi"))
        expect((try? decoder.finish()) == [.text("<thi")], "think tags: EOF flushes the held prefix")
        expect((try? decoder.finish()) == [], "think tags: EOF never flushes twice")
        var terminated = AIStreamDecoder(shape: .openAICompatible)
        _ = try? terminated.feed(contentFrame("<think>r</thi"))
        expect(
            (try? terminated.feed(Data("data: [DONE]\n\n".utf8)))
                == [.thinking, .reasoning("</thi"), .finished],
            "think tags: DONE flushes reasoning before completion")
        expect((try? terminated.finish()) == [], "think tags: EOF after DONE never flushes twice")
        let tools = Data(
            """
            data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"read","arguments":"{}"}}]}}]}

            data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

            data: {"choices":[],"usage":{"prompt_tokens":2,"completion_tokens":3}}

            data: [DONE]

            """.utf8)
        let toolEvents = decodeAll(contentFrame("<think>r</think>") + tools, slice: 7)
        expect(
            toolEvents == [
                .thinking, .reasoning("r"),
                .toolCallRequested(AIToolCall(id: "c1", name: "read", arguments: "{}")),
                .usage(AIUsage(inputTokens: 2, outputTokens: 3)), .finished
            ],
            "think tags: reasoning precedes tools without changing tool, usage or completion order")
        let native = Data(
            """
            data: {"choices":[{"delta":{"reasoning_content":"native"}}]}

            data: {"choices":[{"delta":{"content":"answer"}}]}

            data: [DONE]

            """.utf8)
        expect(
            decodeAll(native, slice: 7) == [.thinking, .reasoning("native"), .text("answer"), .finished],
            "think tags: reasoning_content retains its original event sequence")
    }

    private static func contentFrame(_ content: String) -> Data {
        guard let encoded = try? JSONEncoder().encode(content),
            let quoted = String(bytes: encoded, encoding: .utf8)
        else {
            preconditionFailure("A content string must encode as JSON")
        }
        return Data("data: {\"choices\":[{\"delta\":{\"content\":\(quoted)}}]}\n\n".utf8)
    }

    private static func decodeContent(_ fragments: [String], done: Bool = true) -> [AIStreamEvent] {
        var data = fragments.reduce(into: Data()) { $0 += contentFrame($1) }
        if done { data += Data("data: [DONE]\n\n".utf8) }
        return decodeAll(data, slice: max(1, data.count))
    }

    private static func reasoningText(_ events: [AIStreamEvent]) -> String {
        events.compactMap { event -> String? in
            if case .reasoning(let text) = event { return text }
            return nil
        }.joined()
    }

    private static func answerText(_ events: [AIStreamEvent]) -> String {
        events.compactMap { event -> String? in
            if case .text(let text) = event { return text }
            return nil
        }.joined()
    }

    private static func decodeAll(_ data: Data, slice: Int) -> [AIStreamEvent] {
        var decoder = AIStreamDecoder(shape: .openAICompatible)
        var events: [AIStreamEvent] = []
        var offset = 0
        while offset < data.count {
            let end = min(offset + slice, data.count)
            events += (try? decoder.feed(data[offset..<end])) ?? []
            offset = end
        }
        events += (try? decoder.finish()) ?? []
        return events
    }

    /// A refusal is read, not discarded: the status's line, then what the provider said under it.
    static func refusalsShowTheProvidersOwnWords() {
        func body(_ json: String) -> Data { Data(json.utf8) }
        func shown(_ status: Int, _ json: String, retryAfter: String? = nil) -> String {
            AIProviderFailure.description(
                status: status, body: body(json), retryAfter: retryAfter, secrets: [])
        }
        let general = "The provider rejected the model or request (HTTP 400)."
        expect(
            shown(
                400,
                #"{"error":{"object":"error","type":"invalid_request_error","message":"#
                    + #""Model accounts/fireworks/models/glm-5p3-flash does not support image input."}}"#)
                == "\(general)\n\nModel accounts/fireworks/models/glm-5p3-flash does not support image input.",
            "OpenAI's error shape shows its message under the line")
        expect(
            shown(
                400,
                #"{"error":{"message":"Provider returned error","code":400,"metadata":"#
                    + #"{"raw":"{\"error\":{\"message\":\"Maximum context length is 8192 tokens\"}}","#
                    + #""provider_name":"Fireworks"}}}"#)
                == "\(general)\n\nMaximum context length is 8192 tokens",
            "OpenRouter's nested upstream body is read through its raw string")
        expect(
            shown(
                400,
                #"{"type":"error","error":{"type":"invalid_request_error","message":"prompt is too long"}}"#)
                == "\(general)\n\nprompt is too long",
            "Anthropic's shape too")
        expect(
            shown(
                400, #"[{"error":{"code":400,"message":"API key not valid.","status":"INVALID_ARGUMENT"}}]"#)
                == "\(general)\n\nAPI key not valid.",
            "and Gemini's array")
        expect(
            shown(404, #"{"object":"error","message":"The model `x` does not exist.","code":404}"#)
                == "The provider rejected the model or request (HTTP 404).\n\nThe model `x` does not exist.",
            "and vLLM's")
        expect(
            shown(429, #"{"error":{"message":"You exceeded your current quota."}}"#, retryAfter: "12")
                == "Rate limit reached — retry after 12 seconds.\n\nYou exceeded your current quota.",
            "a status keeps its own line, with the provider's reason under it")
        expect(
            shown(400, "Bad request: unknown field") == "\(general)\n\nBad request: unknown field",
            "a plain-text body is shown as sent")
        expect(
            shown(502, "<html><body>Bad gateway</body></html>")
                == "The provider is temporarily unavailable (HTTP 502).",
            "an HTML error page is not pasted into the chat")
        expect(
            shown(401, "") == "API key rejected — check it in Settings.",
            "an empty body leaves the line alone")
        expect(
            shown(
                502,
                #"{"error":{"message":"Upstream timed out","metadata":{"raw":"<html>Bad gateway</html>"}}}"#)
                == "The provider is temporarily unavailable (HTTP 502).\n\nUpstream timed out",
            "an HTML page nested in the body gives way to the message beside it")
        expect(
            shown(502, #"{"error":"<html><body>Bad gateway</body></html>"}"#)
                == "The provider is temporarily unavailable (HTTP 502).",
            "and is left out when it is all there is")
        expect(
            shown(400, #"{"error":{"message":"Provider returned error","metadata":{"raw":"{\"code\":7}"}}}"#)
                == "\(general)\n\nProvider returned error",
            "an upstream body with no message falls back to the wrapper's")
        expect(
            shown(400, #""Bad request""#) == "\(general)\n\nBad request",
            "a bare JSON string loses its quotes")
        expect(
            shown(400, "[Errno 111] Connection refused") == "\(general)\n\n[Errno 111] Connection refused",
            "text that only starts like JSON is still text")

        let echo = String(repeating: "A", count: AIProviderFailure.bodyLimit)
        let oversized =
            #"{"detail":[{"type":"string_type","msg":"Input should be a valid string","input":"\#(echo)"}]}"#
        expect(
            AIProviderFailure.description(
                status: 422, body: body(oversized).prefix(AIProviderFailure.bodyLimit), retryAfter: nil,
                secrets: [])
                == "The provider rejected the model or request (HTTP 422).\n\nInput should be a valid string",
            "a body the cap cut still gives up the message near its start")
        expect(
            shown(400, #"{"error":{"message":"Half a mess"#) == general,
            "and one cut inside its message shows no fragment of JSON")
        expect(
            shown(400, "[\n  {\"error\": {\"message\": \"Too long\"}") == "\(general)\n\nToo long",
            "a cut array is read the same way, however it is spaced")
        expect(
            shown(400, #"["first error", "second"#) == general, "and a cut list of strings is not shown raw")
        expect(shown(400, "[1, 2,") == general, "nor a cut list of anything else")
        expect(
            shown(400, #"["model"] is not supported"#) == "\(general)\n\n[\"model\"] is not supported",
            "a sentence that opens with a bracket and closes it is still a sentence")
        expect(
            shown(400, "{model} was not found") == "\(general)\n\n{model} was not found",
            "whichever bracket it is")
        expect(
            shown(400, "[request timed out]") == "\(general)\n\n[request timed out]",
            "and so is one that is bracketed from end to end")
        expect(
            shown(
                400,
                #"{"message":"<html>Bad gateway</html>","detail":"Reduce your prompt","padding":"#)
                == "\(general)\n\nReduce your prompt",
            "a cut body's first candidate being an HTML page does not hide the next one")
        expect(
            shown(
                400,
                #"{"error":{"message":"Provider returned error","metadata":{"raw":"{\"error\":{\"mess"}}}"#)
                == "\(general)\n\nProvider returned error",
            "an upstream body that arrived cut falls back to the wrapper's message")
        expect(
            shown(
                422,
                #"{"detail":[{"input":{"error":"boom from a tool"},"msg":"Input should be a valid string","x":"#
            )
                == "The provider rejected the model or request (HTTP 422).\n\nInput should be a valid string",
            "an `error` echoed back in the request does not pass for the message")

        let long = String(repeating: "x", count: AIProviderFailure.messageLimit + 50)
        expect(
            shown(400, #"{"error":{"message":"\#(long)"}}"#).hasSuffix("x…")
                && shown(400, #"{"error":{"message":"\#(long)"}}"#).count
                    == general.count + 2 + AIProviderFailure.messageLimit + 1,
            "a very long message is cut rather than filling the chat")

        let key = "fw_3c8a7b2e91d04f5a"
        let echoed = AIProviderFailure.description(
            status: 400,
            body: body(#"{"error":{"message":"Bad header: Bearer \#(key), also sk-proj-abcdefghijklmnop"}}"#),
            retryAfter: nil, secrets: [key])
        expect(
            !echoed.contains(key) && !echoed.contains("sk-proj-abcdef") && echoed.contains("[redacted]"),
            "the key, a bearer token and key-shaped strings never reach the transcript")

        let filler = String(repeating: "x", count: AIProviderFailure.messageLimit - 8)
        let straddling = AIProviderFailure.description(
            status: 400, body: body(#"{"error":{"message":"\#(filler) sk-proj-abcdefghijklmnop"}}"#),
            retryAfter: nil, secrets: [])
        expect(
            !straddling.contains("sk-pro"),
            "a key the cut lands inside is redacted first, not left half-shown")
        expect(
            AIProviderFailure.redacted("Invalid key: abc123.", secrets: ["abc123"])
                == "Invalid key: [redacted].",
            "a short key is redacted too")
        expect(
            AIProviderFailure.redacted("Port 7 refused key 7 (70 tries)", secrets: ["7", ""])
                == "Port [redacted] refused key [redacted] (70 tries)",
            "but only as a whole word, so it cannot eat into a longer one")
        expect(
            AIProviderFailure.redacted("Invalid key: abcdef", secrets: ["abcdef"])
                == "Invalid key: [redacted]",
            "a short key with no digit in it is a key all the same")
        expect(
            AIProviderFailure.redacted("Received API Key = sk-1234", secrets: ["sk-1234"])
                == "Received API Key = [redacted]",
            "as is a local proxy's short key, which no key shape would catch")
    }

    static func brokenStreamsFailLoudly() {
        var decoder = AIStreamDecoder(shape: .openAICompatible)
        let failure = Data(
            """
            data: {"choices":[{"delta":{"content":"Par"}}]}

            data: {"error":{"message":"Provider returned error","code":502}}

            data: {"choices":[{"delta":{"content":"never"}}]}

            """.utf8)
        var events: [AIStreamEvent] = []
        var thrown: Error?
        do { events = try decoder.feed(failure) } catch { thrown = error }
        expect(
            thrown as? AIProviderError == .responseFailed("Provider returned error"),
            "a mid-stream error payload fails with the provider's message")
        expect(decoder.isTerminal, "a mid-stream error ends the stream")
        expect(events.isEmpty, "nothing after the error is decoded")

        var relayed = AIStreamDecoder(shape: .openAICompatible, secrets: ["hunter2-gateway-key"])
        let upstream =
            Data(
                (#"data: {"error":{"message":"Provider returned error","code":400,"metadata":{"raw":"#
                    + #""{\"error\":{\"message\":\"Too long for key hunter2-gateway-key\"}}"}}}"#).utf8)
            + Data("\n\n".utf8)
        var relayedError: Error?
        do { _ = try relayed.feed(upstream) } catch { relayedError = error }
        expect(
            relayedError as? AIProviderError == .responseFailed("Too long for key [redacted]"),
            "a mid-stream error reads through to the upstream reason, with the connection's key out")

        var paged = AIStreamDecoder(shape: .openAICompatible)
        let page = Data(#"data: {"error":{"message":"<html>Bad gateway</html>"}}"#.utf8) + Data("\n\n".utf8)
        var pagedError: Error?
        do { _ = try paged.feed(page) } catch { pagedError = error }
        expect(
            pagedError as? AIProviderError
                == .responseFailed("The provider stopped the response with an error."),
            "a mid-stream error that is only an HTML page says so in szcast's own words")

        var bracketed = AIStreamDecoder(shape: .openAICompatible)
        let prose =
            Data(#"data: {"error":{"message":"[\"model\"] is not supported"}}"#.utf8) + Data("\n\n".utf8)
        var bracketedError: Error?
        do { _ = try bracketed.feed(prose) } catch { bracketedError = error }
        expect(
            bracketedError as? AIProviderError == .responseFailed(#"["model"] is not supported"#),
            "a mid-stream message that opens with a bracket is still shown")

        var malformed = AIStreamDecoder(shape: .openAICompatible)
        let garbage = Data("data: {not json\n\n".utf8)
        expect(
            (try? malformed.feed(garbage)) == nil,
            "unparseable JSON is rejected rather than skipped")
        expect(malformed.isTerminal, "a malformed frame ends the stream")

        var overloaded = AIStreamDecoder(shape: .anthropic)
        let said =
            Data(
                #"data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#.utf8)
            + Data("\n\n".utf8)
        var overloadedError: Error?
        do { _ = try overloaded.feed(said) } catch { overloadedError = error }
        expect(
            overloadedError?.localizedDescription
                == "The provider stopped the response with an error.\n\nOverloaded",
            "an Anthropic error event shows what it said under the line")

        var echoing = AIStreamDecoder(shape: .anthropic, secrets: ["hunter2-gateway-key"])
        let echoed =
            Data(
                #"data: {"type":"error","error":{"type":"api_error","message":"Bad key hunter2-gateway-key"}}"#
                    .utf8)
            + Data("\n\n".utf8)
        var echoedError: Error?
        do { _ = try echoing.feed(echoed) } catch { echoedError = error }
        expect(
            echoedError?.localizedDescription.hasSuffix("Bad key [redacted]") == true,
            "and never the key the connection was using")

        var pagedAnthropic = AIStreamDecoder(shape: .anthropic)
        let anthropicPage =
            Data(
                #"data: {"type":"error","error":{"type":"api_error","message":"<html>Bad gateway</html>"}}"#
                    .utf8)
            + Data("\n\n".utf8)
        var pagedAnthropicError: Error?
        do { _ = try pagedAnthropic.feed(anthropicPage) } catch { pagedAnthropicError = error }
        expect(
            pagedAnthropicError?.localizedDescription == "The provider stopped the response with an error.",
            "nor an HTML page in place of a message")

        var anthropic = AIStreamDecoder(shape: .anthropic)
        let rejected = Data(
            "data: {\"type\":\"error\",\"error\":{\"type\":\"authentication_error\"}}\n\n".utf8)
        var anthropicError: Error?
        do { _ = try anthropic.feed(rejected) } catch { anthropicError = error }
        expect(
            anthropicError as? AIProviderError
                == .responseFailed("API key rejected — check it in Settings."),
            "an Anthropic error event names the cause without echoing the key")

        var silent = AIStreamDecoder(shape: .openAICompatible)
        let truncated = Data("data: {\"choices\":[{\"delta\":{\"content\":\"half\"}}]}\n\n".utf8)
        let partial = (try? silent.feed(truncated)) ?? []
        expect(partial == [.text("half")], "text before a cut-off is still delivered")
        expect(!silent.isTerminal, "a stream without a done marker stays open for the caller to fail")
    }

    static func brandsResolveFromModelIDs() {
        let expected: [(String, AIBrand?)] = [
            ("openai/gpt-oss-20b", .openAI), ("o4-mini", .openAI), ("o3", .openAI),
            ("anthropic/claude-sonnet-4", .claude), ("google/gemma-3-27b-it", .gemini),
            ("x-ai/grok-4", .x), ("deepseek/deepseek-r1", .deepSeek), ("qwen/qwq-32b", .qwen),
            ("mistralai/codestral-2501", .mistral), ("meta-llama/llama-3.3-70b", .meta),
            ("moonshotai/kimi-k2", .kimi), ("minimax/minimax-m1", .miniMax),
            ("perplexity/sonar-pro", .perplexity), ("z-ai/glm-4.5", .zai),
            ("openrouter/auto", .openRouter), ("cohere/command-r", nil), ("o10", nil)
        ]
        for (model, brand) in expected {
            expect(
                AIBrand.resolve(model: model) == brand, "\(model) resolves to \(String(describing: brand))")
        }
        expect(
            AIBrand.resolve(provider: .anthropic, model: "whatever") == .claude,
            "a vendor endpoint names its brand regardless of the model id")
        expect(
            AIBrand.resolve(provider: .openAICompatible, model: "deepseek-chat") == .deepSeek,
            "a compatible endpoint resolves the brand from the model id")
    }

    static func codexQueuedWritesRetire() async throws {
        let (client, root) = try await pausedCodexClient()
        defer {
            client.stop()
            try? FileManager.default.removeItem(at: root)
        }
        var filling = false
        let bulk = Task {
            filling = true
            return try await client.request(
                method: "bulk", params: ["data": String(repeating: "x", count: 4_000_000)],
                timeout: .seconds(5))
        }
        while !filling { await Task.yield() }
        var queued = false
        let cancelled = Task {
            queued = true
            return try await client.request(method: "cancelled")
        }
        while !queued { await Task.yield() }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            expect(false, "cancellation finishes the waiting request")
        } catch {
            expect(error is CancellationError, "cancellation preserves CancellationError")
        }
        do {
            _ = try await client.request(method: "expired", timeout: .milliseconds(50))
            expect(false, "a queued request can time out while stdin is blocked")
        } catch CodexAppServerClient.ClientError.timedOut {
        } catch {
            expect(false, "a queued request reports its timeout: \(error)")
        }
        let alreadyCancelled = Task { try await client.request(method: "already-cancelled") }
        alreadyCancelled.cancel()
        _ = await alreadyCancelled.result
        try Data().write(to: root.appendingPathComponent("resume"))
        _ = try await bulk.value
        _ = try await client.request(method: "barrier")
        let received = try String(contentsOf: root.appendingPathComponent("received"), encoding: .utf8)
        expect(!received.contains("cancelled"), "cancelled writes never reach the peer")
        expect(!received.contains("expired"), "expired writes never reach the peer")
        expect(received.contains("bulk\nbarrier"), "an in-flight frame finishes before the next write")
    }

    static func codexStopDropsQueuedWrites() async throws {
        let (client, root) = try await pausedCodexClient()
        defer {
            client.stop()
            try? FileManager.default.removeItem(at: root)
        }
        var filling = false
        let bulk = Task {
            filling = true
            return try await client.request(
                method: "bulk", params: ["data": String(repeating: "x", count: 4_000_000)])
        }
        while !filling { await Task.yield() }
        var queued = false
        let queuedWrite = Task {
            queued = true
            return try await client.request(method: "stopped")
        }
        while !queued { await Task.yield() }
        client.stop()
        _ = await bulk.result
        _ = await queuedWrite.result
        try Data().write(to: root.appendingPathComponent("resume"))
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !FileManager.default.fileExists(atPath: root.appendingPathComponent("exited").path),
            ContinuousClock.now < deadline
        {
            try await Task.sleep(for: .milliseconds(10))
        }
        expect(
            FileManager.default.fileExists(atPath: root.appendingPathComponent("exited").path),
            "Stop closes stdin after the in-flight frame")
        let received = try String(contentsOf: root.appendingPathComponent("received"), encoding: .utf8)
        expect(!received.contains("stopped"), "Stop retires writes still waiting on the queue")
    }

    static func pausedCodexClient() async throws -> (CodexAppServerClient, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ai-provider-codex-\(UUID().uuidString)")
        let client = CodexAppServerClient(workspace: root)
        client.launchSettings = {
            InstalledAILaunch(
                commandPath: CommandLine.arguments[0], environment: ["SZCAST_TEST_CODEX_ROOT": root.path])
        }
        try await client.start()
        _ = try await client.request(method: "pause")
        return (client, root)
    }

    static func codexPeer() throws {
        guard let path = ProcessInfo.processInfo.environment["SZCAST_TEST_CODEX_ROOT"] else {
            throw CocoaError(.fileNoSuchFile)
        }
        let root = URL(fileURLWithPath: path)
        let log = root.appendingPathComponent("received")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        defer {
            try? handle.close()
            try? Data().write(to: root.appendingPathComponent("exited"))
        }
        while let line = readLine() {
            guard let data = line.data(using: .utf8),
                let request = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                let method = request["method"] as? String
            else { continue }
            try handle.write(contentsOf: Data("\(method)\n".utf8))
            if let id = request["id"] as? Int {
                var reply = try JSONSerialization.data(withJSONObject: ["id": id, "result": [:]])
                reply.append(0x0A)
                try FileHandle.standardOutput.write(contentsOf: reply)
            }
            if method == "pause" {
                while !FileManager.default.fileExists(atPath: root.appendingPathComponent("resume").path) {
                    Thread.sleep(forTimeInterval: 0.002)
                }
            }
        }
    }

    static func codexProtocolFramesRoundTrip() {
        let request = try? CodexAppServerProtocol.request(
            id: 7, method: "account/read", params: ["refreshToken": false])
        let requestObject = request.flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }
        expect((requestObject?["id"] as? Int) == 7, "Codex requests keep numeric IDs")
        expect(
            requestObject?["method"] as? String == "account/read",
            "Codex requests keep their method")

        let response = Data("{\"id\":7,\"result\":{\"ok\":true}}".utf8)
        if case .response(let id, let result) = CodexAppServerProtocol.parse(response) {
            expect(id == 7, "Codex responses route to the pending request")
            expect(result["ok"]?.boolValue == true, "Codex response values preserve booleans")
        } else {
            expect(false, "a valid Codex response parses")
        }
    }

    static func onDeviceSelectionsRoundTripAndLead() {
        let encoded = try? JSONEncoder().encode(AIModelSelection.appleIntelligence)
        let decoded = encoded.flatMap { try? JSONDecoder().decode(AIModelSelection.self, from: $0) }
        expect(decoded == .appleIntelligence, "the on-device selection survives a round trip")
        expect(
            AIModelSelection.appleIntelligence.model == AppleIntelligence.modelID,
            "the on-device selection reports a stable model id")
        expect(
            AIModelSelection.appleIntelligence.source == .appleIntelligence,
            "the on-device selection is its own source")
        expect(
            AIModelSelection.appleIntelligence.isOnDevice
                && !AIModelSelection.codex(model: "gpt-5", effort: nil).isOnDevice,
            "only the on-device selection reads as on device")

        let legacy = Data(#"{"chatGPT":{"model":"gpt-5","effort":"high"}}"#.utf8)
        expect(
            (try? JSONDecoder().decode(AIModelSelection.self, from: legacy))
                == .codex(model: "gpt-5", effort: "high"),
            "the old ChatGPT selection migrates to the installed Codex route")

        let suite = "AIProviderTests.onDevice"
        let defaults = isolatedDefaults(suite)
        defer { discardSuite(suite, defaults) }

        let store = AISettingsStore(defaults: defaults, isAppleIntelligenceAvailable: { true })
        expect(
            store.defaultModel == .appleIntelligence,
            "the on-device route is the default on an unconfigured Mac")

        // A configured connection must not be displaced by resolution running a second time.
        let connectionID = UUID()
        store.save(AIConnection(id: connectionID, name: "Local", models: ["m"]))
        store.select(.api(connection: connectionID, model: "m", effort: nil))
        store.resolveDefaultModel()
        expect(
            store.defaultModel == .api(connection: connectionID, model: "m", effort: nil),
            "resolution never overrides a selection the reader made")

        // A removed connection falls forward to the route that is always configured.
        store.removeConnection(id: connectionID)
        expect(
            store.defaultModel == .appleIntelligence,
            "a removed connection falls forward to the on-device route")

        let without = AISettingsStore(defaults: defaults, isAppleIntelligenceAvailable: { false })
        without.resolveDefaultModel()
        expect(
            without.defaultModel == .appleIntelligence,
            "an unavailable model does not silently reroute a stored on-device selection")
    }

    static func settingsPersistAndRepairSelections() {
        let suite = "AIProviderTests.persistence"
        let defaults = isolatedDefaults(suite)
        defer { discardSuite(suite, defaults) }
        let firstID = UUID()
        let secondID = UUID()

        var first = AIConnection(
            id: firstID, name: "  Work  ", provider: .openRouter,
            models: [" model-a ", "model-a", "model-b"],
            reasoningOptions: [
                "model-b": .init(efforts: ["medium", "low"], defaultEffort: "medium")
            ])
        first.baseURL = " https://openrouter.ai/api/v1 "
        let store = AISettingsStore(defaults: defaults)
        store.save(first)
        store.save(
            AIConnection(id: secondID, provider: .gemini, models: ["gemini-model"]))
        expect(store.connections.first?.name == "Work", "connection names are normalized")
        expect(
            store.connections.first?.models == ["model-a", "model-b"],
            "models are trimmed and deduplicated")
        expect(
            store.defaultModel == .api(connection: firstID, model: "model-a", effort: nil),
            "the first saved model becomes the default")
        store.select(.api(connection: firstID, model: "model-b", effort: "low"))
        store.selectCleanup(.api(connection: secondID, model: "gemini-model", effort: nil))

        let reopened = AISettingsStore(defaults: defaults)
        expect(reopened.connections == store.connections, "connection metadata survives a restart")
        expect(reopened.defaultModel == store.defaultModel, "the default model survives a restart")
        expect(
            reopened.cleanupModel == .api(connection: secondID, model: "gemini-model", effort: nil),
            "the cleanup model persists independently from default AI model")
        reopened.removeConnection(id: firstID)
        expect(
            reopened.defaultModel
                == .api(
                    connection: secondID, model: "gemini-model", effort: nil),
            "removing the default connection falls forward to another API model")
        reopened.clearDefaultModel()
        reopened.enableRoute(.api(secondID))
        expect(reopened.defaultModel == nil, "clearing the default AI model stays unset cleanly")
        reopened.removeConnection(id: secondID)
        expect(reopened.cleanupModel == nil, "removing a connection clears its cleanup model")

        let staleLocalSuite = "AIProviderTests.staleLocalText"
        let staleLocalDefaults = isolatedDefaults(staleLocalSuite)
        defer { discardSuite(staleLocalSuite, staleLocalDefaults) }
        if let encoded = try? JSONEncoder().encode(AIModelSelection.localText(model: "qwen3-0.6b")) {
            staleLocalDefaults.set(encoded, forKey: AppSettingsKey.aiDefaultModel.rawValue)
            staleLocalDefaults.set(encoded, forKey: AppSettingsKey.aiCleanupModel.rawValue)
        }
        staleLocalDefaults.set(
            ["localText": ["qwen3-0.6b", "s1-mini"]],
            forKey: AppSettingsKey.aiShownModels.rawValue
        )
        let healed = AISettingsStore(defaults: staleLocalDefaults)
        expect(healed.defaultModel != .localText(model: "qwen3-0.6b"), "removed localText defaultModel is repaired")
        expect(healed.cleanupModel == nil, "removed localText cleanupModel is cleared")
        expect(healed.shownModels["localText"] == nil, "stale localText entries are pruned cleanly")
    }

    static func installedModelLoadingPreferencePersists() {
        let suite = "AIProviderTests.installedModelLoading"
        let defaults = isolatedDefaults(suite)
        defer { discardSuite(suite, defaults) }
        let store = AISettingsStore(defaults: defaults)
        expect(
            store.enabledInstalledProviders.isEmpty,
            "installed providers are disabled by default")
        store.setInstalledProviderEnabled(true, for: .claude)
        store.setInstalledProviderEnabled(false, for: .openCode)
        let reopened = AISettingsStore(defaults: defaults)
        expect(
            reopened.enabledInstalledProviders == [.claude],
            "an enabled provider survives a restart")
        expect(
            !reopened.enabledInstalledProviders.contains(.openCode),
            "a provider toggle survives a restart")
    }

    static func installedOverridesPersistAndResolve() {
        let suite = "AIProviderTests.installedOverrides"
        let defaults = isolatedDefaults(suite)
        defer { discardSuite(suite, defaults) }
        let kept = KeptVariables()
        let environmentStore = InstalledAIEnvironmentStore(
            values: { kept.values[$0] ?? [:] }, save: { kept.values[$1] = $0 })
        let store = AISettingsStore(defaults: defaults, environmentStore: environmentStore)
        expect(store.launch(for: .codex) == InstalledAILaunch(), "a tool left alone has no override")
        store.setCommandPath("  ~/bin/codex \n", for: .codex)
        expect(store.override(for: .codex).commandPath == "~/bin/codex", "a path is kept trimmed")
        expect(store.launchRevisions[.codex] == 1, "and setting it counts as a change to the launch")
        store.setCommandPath("~/bin/codex", for: .codex)
        expect(store.launchRevisions[.codex] == 1, "the same path again is no change")
        try? store.setEnvironment(
            [
                InstalledAIVariable(name: "HTTPS_PROXY", value: "http://127.0.0.1:9"),
                InstalledAIVariable(name: "HTTPS_PROXY", value: "a second one"),
                InstalledAIVariable(name: "not a name", value: "x"),
                InstalledAIVariable(name: "CODEX_HOME", value: "/tmp/home")
            ], for: .codex)
        expect(
            store.override(for: .codex).environmentNames == ["HTTPS_PROXY", "CODEX_HOME"],
            "variables keep their order, without a repeated or an unusable name")
        expect(
            defaults.data(forKey: AppSettingsKey.aiInstalledOverrides.rawValue)
                .flatMap { String(bytes: $0, encoding: .utf8) }?.contains("127.0.0.1") == false,
            "and no value is written to settings")
        let reopened = AISettingsStore(defaults: defaults, environmentStore: environmentStore)
        expect(
            reopened.launch(for: .codex)
                == InstalledAILaunch(
                    commandPath: "~/bin/codex",
                    environment: ["HTTPS_PROXY": "http://127.0.0.1:9", "CODEX_HOME": "/tmp/home"]),
            "a launch after a restart has the path and the values")
        expect(
            (try? reopened.environment(for: .codex))?.map(\.name) == ["HTTPS_PROXY", "CODEX_HOME"],
            "and the editor lists them in the order they were entered")
        reopened.setCommandPath("", for: .codex)
        try? reopened.setEnvironment([], for: .codex)
        expect(
            defaults.object(forKey: AppSettingsKey.aiInstalledOverrides.rawValue) == nil
                && kept.values[.codex]?.isEmpty == true,
            "clearing both leaves nothing stored")

        let home = NSHomeDirectory()
        let present: (String) -> Bool = { $0 == home + "/bin/codex" }
        expect(InstalledAILaunch().command(isExecutable: present) == .automatic, "no path looks up")
        expect(
            InstalledAILaunch(commandPath: "~/bin/codex").command(isExecutable: present)
                == .executable(URL(fileURLWithPath: home + "/bin/codex")),
            "a path under the home folder may be written with a tilde")
        expect(
            InstalledAILaunch(commandPath: "/opt/none/codex").command(isExecutable: present)
                == .missing(path: "/opt/none/codex"),
            "a path with nothing to run is reported, never replaced by a lookup")
        expect(
            InstalledAILaunch(commandPath: "codex").command(isExecutable: { _ in true })
                == .missing(path: "codex"),
            "a bare name is not a path")
    }

    static func aFailedKeychainReadIsNeverSavedOver() {
        let suite = "AIProviderTests.failedKeychainRead"
        let defaults = isolatedDefaults(suite)
        defer { discardSuite(suite, defaults) }
        let kept = KeptVariables()
        kept.values[.claude] = ["HTTPS_PROXY": "http://127.0.0.1:9"]
        let working = InstalledAIEnvironmentStore(
            values: { kept.values[$0] ?? [:] }, save: { kept.values[$1] = $0 })
        try? AISettingsStore(defaults: defaults, environmentStore: working).setEnvironment(
            [InstalledAIVariable(name: "HTTPS_PROXY", value: "http://127.0.0.1:9")], for: .claude)
        let locked = InstalledAIEnvironmentStore(
            values: { _ in throw KeychainUnreadable() }, save: { kept.values[$1] = $0 })
        let store = AISettingsStore(defaults: defaults, environmentStore: locked)
        expect(
            (try? store.environment(for: .claude)) == nil,
            "a read that fails is an error, never a list of names without values")
        expect(
            (try? store.setEnvironment(
                [InstalledAIVariable(name: "HTTPS_PROXY", value: "")], for: .claude)) == nil,
            "and saving over values that could not be read fails")
        expect(
            kept.values[.claude] == ["HTTPS_PROXY": "http://127.0.0.1:9"],
            "so the stored value survives")
        expect(
            store.launch(for: .claude).environment.isEmpty,
            "a launch that cannot read the values starts without them")
    }

    static func aLaunchInheritsTheReadersVariablesNotszcastsOwn() {
        let launch = InstalledAILaunch(
            environment: [
                "PATH": "/reader/bin", "HTTPS_PROXY": "proxy", "NO_COLOR": "0",
                "OPENCODE_CONFIG_CONTENT": "{}", "1BAD": "x"
            ])
        let inherited = launch.inherited(
            for: .openCode, base: ["PATH": "/usr/bin", "HOME": "/Users/reader", "NO_COLOR": "1"])
        expect(
            inherited["PATH"] == "/reader/bin" && inherited["HTTPS_PROXY"] == "proxy"
                && inherited["HOME"] == "/Users/reader",
            "the reader's variables lie over the app's own")
        expect(
            inherited["OPENCODE_CONFIG_CONTENT"] == nil
                && inherited["NO_COLOR"] == "1" && inherited["1BAD"] == nil,
            "but never one szcast sets itself, nor one that is not a variable name")
        expect(
            launch.inherited(for: .claude, base: [:])["OPENCODE_CONFIG_CONTENT"] == "{}",
            "a name only another tool reserves is an ordinary variable here")
        expect(
            InstalledAIKind.allCases.allSatisfy { kind in
                kind.managedEnvironment.keys.allSatisfy(kind.isManagedVariable)
            },
            "every variable a tool is launched with is one the reader cannot replace")
    }

    static func switchedOffRoutesLeaveTheDefault() {
        let suite = "AIProviderTests.disabledRoutes"
        let defaults = isolatedDefaults(suite)
        defer { discardSuite(suite, defaults) }
        let store = AISettingsStore(defaults: defaults)
        let first = AIConnection(provider: .openRouter, models: ["first-model"])
        let second = AIConnection(provider: .gemini, models: ["second-model"])
        store.save(first)
        store.save(second)
        expect(store.defaultModel?.source == .api(first.id), "the first connection is the default")
        store.setRoute(.api(first.id), enabled: false)
        expect(
            store.defaultModel?.source == .api(second.id),
            "switching the default's connection off moves the default to one still on")
        let reopened = AISettingsStore(defaults: defaults)
        expect(
            !reopened.isRouteEnabled(.api(first.id)) && reopened.isRouteEnabled(.api(second.id)),
            "a switched-off connection stays off after a restart")
        reopened.setRoute(.appleIntelligence, enabled: false)
        expect(
            !reopened.isRouteEnabled(.appleIntelligence),
            "the on-device model can be switched off like a connection")
        reopened.setRoute(.api(first.id), enabled: true)
        reopened.removeConnection(id: second.id)
        expect(
            reopened.defaultModel?.source == .api(first.id),
            "with the other one gone, the connection switched back on becomes the default")
        reopened.removeConnection(id: first.id)
        expect(
            !reopened.disabledRoutes.contains(AIModelSource.api(first.id).storageKey),
            "removing a connection forgets that it was switched off")
    }

    static func shownModelsFilterThePicker() {
        let suite = "AIProviderTests.shownModels"
        let defaults = isolatedDefaults(suite)
        defer { discardSuite(suite, defaults) }
        let store = AISettingsStore(defaults: defaults)
        let available = ["a", "b", "c"]
        expect(
            available.allSatisfy { store.isModelShown($0, in: .openCode) },
            "a route nobody has trimmed lists every model")
        store.setModel("b", shown: false, in: .openCode, available: available)
        let reopened = AISettingsStore(defaults: defaults)
        expect(
            reopened.isModelShown("a", in: .openCode) && !reopened.isModelShown("b", in: .openCode),
            "an unticked model stays out of the picker after a restart")
        expect(
            !reopened.isModelShown("d", in: .openCode),
            "a trimmed route does not list a model it adds later")
        expect(
            reopened.isModelShown("b", in: .claude),
            "trimming one route leaves the others listing everything")
        reopened.setModel("b", shown: true, in: .openCode, available: available)
        expect(
            reopened.shownModels[AIModelSource.openCode.storageKey] == nil
                && reopened.isModelShown("d", in: .openCode),
            "ticking every model back returns the route to listing all, later ones included")
        reopened.hideAllModels(in: .openCode)
        expect(
            available.allSatisfy { !reopened.isModelShown($0, in: .openCode) },
            "Hide All leaves nothing but the default listed")
        let connection = AIConnection(provider: .openRouter, models: ["x", "y"])
        reopened.save(connection)
        reopened.setModel("y", shown: false, in: .api(connection.id), available: connection.models)
        reopened.removeConnection(id: connection.id)
        expect(
            reopened.shownModels[AIModelSource.api(connection.id).storageKey] == nil,
            "removing a connection forgets which of its models were shown")
    }

    static func subscriptionSelectionsReconcile() {
        let suite = "AIProviderTests.subscription"
        let defaults = isolatedDefaults(suite)
        defer { discardSuite(suite, defaults) }
        let store = AISettingsStore(defaults: defaults)
        let model = ChatGPTSubscription.Model(
            id: "gpt", name: "GPT",
            efforts: [
                .init(id: "low", detail: nil), .init(id: "high", detail: nil)
            ], defaultEffort: "high", isDefault: true)
        store.select(.codex(model: "gpt", effort: "missing"))
        store.reconcile(codexModels: [model], isUnavailable: false)
        expect(
            store.defaultModel == .codex(model: "gpt", effort: "high"),
            "a removed reasoning tier falls back to the model default")
        store.reconcile(codexModels: [], isUnavailable: true)
        expect(store.defaultModel == nil, "signing out clears an unusable Codex default")

        store.select(.claude(model: "removed", effort: nil))
        store.reconcile(
            installed: .claude,
            models: [InstalledAIModel(id: "sonnet", name: "Claude Sonnet")],
            isUnavailable: false)
        expect(
            store.defaultModel == .claude(model: "sonnet", effort: nil),
            "an installed catalog replaces a model alias that disappeared")
        store.reconcile(installed: .claude, models: [], isUnavailable: true)
        expect(store.defaultModel == nil, "signing out clears an unusable Claude default")
    }

    static func installedCLIStreamsDecode() {
        let openCodeText = Data(
            #"{"type":"text","sessionID":"ses_1","part":{"text":"Hello"}}"#.utf8)
        expect(
            InstalledAIStreamDecoder.decode(openCodeText, kind: .openCode)
                == InstalledAIStreamFrame(events: [.text("Hello")], sessionID: "ses_1"),
            "OpenCode text and its cleanup session decode together")
        let openCodeReasoning = Data(
            #"{"type":"reasoning","sessionID":"ses_1","part":{"text":"Weighing it"}}"#.utf8)
        expect(
            InstalledAIStreamDecoder.decode(openCodeReasoning, kind: .openCode).events
                == [.reasoning("\n\nWeighing it")],
            "OpenCode reasoning opens its own block")
        let openCodeStep = Data(
            #"""
            {"type":"step_finish","sessionID":"ses_1","part":{"cost":0.25,"tokens":{"input":12,
            "output":4,"reasoning":3,"cache":{"read":5,"write":1}}}}
            """#.utf8)
        let openCodeFrame = InstalledAIStreamDecoder.decode(openCodeStep, kind: .openCode)
        expect(
            openCodeFrame.events == [
                .usage(
                    AIUsage(
                        inputTokens: 12, outputTokens: 7, cachedInputTokens: 6,
                        reasoningTokens: 3, costUSD: 0.25))
            ] && !openCodeFrame.completed,
            "an OpenCode step reports usage and leaves the finish to the clean exit")
        let openCodeError = Data(
            #"{"type":"error","sessionID":"","error":{"type":"unknown","message":"No provider"}}"#.utf8)
        let openCodeErrorFrame = InstalledAIStreamDecoder.decode(openCodeError, kind: .openCode)
        expect(
            openCodeErrorFrame.error == "No provider" && openCodeErrorFrame.sessionID == nil,
            "an OpenCode error before any session fails the turn with nothing to delete")
        let openCodeModels = #"""
            {"location":{"directory":"/w"},"data":[
            {"id":"gpt-5","providerID":"openai","name":"GPT-5",
            "capabilities":{"tools":true,"input":["text","image"],"output":["text"]},
            "variants":[{"id":"high"},{"id":"low"},{"id":"minimal"}]},
            {"id":"glm-4.6","providerID":"zai","name":"GLM 4.6",
            "capabilities":{"tools":true,"input":["text"],"output":["text"]},"variants":[]},
            {"id":"claude-sonnet-4-5","providerID":"anthropic","name":"Claude Sonnet 4.5",
            "capabilities":{"tools":true,"input":["text","image","pdf"],"output":["text"]},
            "variants":[]}]}
            """#
        let openCodeCatalog = InstalledAIModel.openCodeCatalog(openCodeModels)
        expect(
            openCodeCatalog.map(\.id) == [
                "anthropic/claude-sonnet-4-5", "openai/gpt-5", "zai/glm-4.6"
            ],
            "OpenCode models are listed by their provider-qualified reference")
        expect(
            openCodeCatalog[1].efforts.map(\.id) == ["minimal", "low", "high"],
            "OpenCode variants become efforts in reasoning order")
        expect(
            openCodeCatalog.map(\.acceptsImages) == [true, true, false],
            "OpenCode takes images only where the model's input does")
        expect(
            openCodeCatalog.allSatisfy(\.supportsTools),
            "OpenCode retains advertised tool support")
        let textOnlyModels = #"""
            {"data":[{"id":"text","providerID":"local","capabilities":{"tools":false}},
            {"id":"unknown","providerID":"local"}]}
            """#
        expect(
            InstalledAIModel.openCodeCatalog(textOnlyModels).map(\.supportsTools) == [false, false],
            "OpenCode models without advertised tool support do not offer tools")
        expect(
            InstalledAIModel.openCodeCatalog("Error: server failed to start").isEmpty,
            "an OpenCode answer that is not the model list yields no models")

        let claudeText = Data(
            #"{"type":"stream_event","event":{"delta":{"type":"text_delta","text":"Hi"}}}"#.utf8)
        expect(
            InstalledAIStreamDecoder.decode(claudeText, kind: .claude).events == [.text("Hi")],
            "Claude partial text decodes without replaying its full assistant message")
        let claudeFinish = Data(
            #"{"type":"result","is_error":false,"usage":{"input_tokens":8,"output_tokens":3}}"#.utf8)
        let claudeFrame = InstalledAIStreamDecoder.decode(claudeFinish, kind: .claude)
        expect(
            claudeFrame.events == [.usage(AIUsage(inputTokens: 8, outputTokens: 3))]
                && claudeFrame.completed,
            "Claude result usage ends the stream")

        let cursorDelta = Data(
            #"{"type":"assistant","timestamp_ms":1,"message":{"content":[{"type":"text","text":"Hi"}]}}"#
                .utf8)
        expect(
            InstalledAIStreamDecoder.decode(cursorDelta, kind: .cursor).events == [.text("Hi")],
            "Cursor live deltas decode as text")
        let cursorFlush = Data(
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Hi"}]}}"#.utf8)
        expect(
            InstalledAIStreamDecoder.decode(cursorFlush, kind: .cursor).events.isEmpty,
            "Cursor buffered flushes without timestamp_ms are ignored")
        let cursorDone = Data(#"{"type":"result","subtype":"success","result":"Hi"}"#.utf8)
        expect(
            InstalledAIStreamDecoder.decode(cursorDone, kind: .cursor).completed,
            "Cursor result ends the stream")
        let cursorSession = Data(
            #"{"type":"system","subtype":"init","session_id":"ses_cursor"}"#.utf8)
        expect(
            InstalledAIStreamDecoder.decode(cursorSession, kind: .cursor).sessionID == "ses_cursor",
            "Cursor system init carries the session id for cleanup")
        let grokText = Data(
            #"{"type":"stream_event","session_id":"ses_g","event":{"delta":{"type":"text_delta","text":"Yo"}}}"#
                .utf8)
        let grokTextFrame = InstalledAIStreamDecoder.decode(grokText, kind: .grok)
        expect(
            grokTextFrame.events == [.text("Yo")] && grokTextFrame.sessionID == "ses_g",
            "Grok partial text reuses the Claude stream shape and keeps the session id")
        let grokFinish = Data(
            #"{"type":"result","is_error":false,"session_id":"ses_g","usage":{"input_tokens":5,"output_tokens":1}}"#
                .utf8)
        let grokFrame = InstalledAIStreamDecoder.decode(grokFinish, kind: .grok)
        expect(
            grokFrame.events == [.usage(AIUsage(inputTokens: 5, outputTokens: 1))]
                && grokFrame.completed && grokFrame.sessionID == "ses_g",
            "Grok result usage ends the stream and names the session to delete")
        let grokError = Data(
            #"{"type":"result","subtype":"error_during_execution","is_error":true,"errors":["Not signed in."],"session_id":""}"#
                .utf8)
        let grokErrorFrame = InstalledAIStreamDecoder.decode(grokError, kind: .grok)
        expect(
            grokErrorFrame.error == "Not signed in." && grokErrorFrame.sessionID == nil
                && !grokErrorFrame.completed,
            "Grok execution errors name the cause, not Claude, and ignore an empty session id")
        let grokBare = Data(#"{"type":"result","is_error":true}"#.utf8)
        expect(
            InstalledAIStreamDecoder.decode(grokBare, kind: .grok).error
                == "Grok could not finish the response.",
            "a Grok error with no cause still names Grok")
    }

    /// A secret on argv is in `ps`, and a key Codex does not know is a server that never starts.

    /// Only running the launch proves a server gets its own names; `printenv` stands in for it.

    /// Two spellings of handle and key must never meet in one variable, or a secret changes hands.

    private static func value(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else {
            return nil
        }
        return arguments[index + 1]
    }

    private static func run(
        _ launch: (path: String, arguments: [String]), environment: [String: String]
    ) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launch.path)
        process.arguments = launch.arguments
        process.environment = environment.merging(["PATH": "/usr/bin:/bin"]) { value, _ in value }
        let output = Pipe()
        process.standardOutput = output
        guard (try? process.run()) != nil else { return "<did not start>" }
        process.waitUntilExit()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        return String(bytes: data, encoding: .utf8) ?? ""
    }

    private static let renamingArguments =
        #"mcp_servers.szcast-files.args=["-c","set -- \"$TC_MCP_0_0\" \"$@\"; "#
        + #"unset TC_MCP_0_0; export API_KEY=\"${1}\"; shift 1; "#
        + #"exec \"$@\"","szcast-mcp","/usr/local/bin/node","server.js","--root=/tmp"]"#

    /// Spelled through a joined literal so no shell hook mistakes the key for a dotfile.
    private static let forwardedVariables =
        "mcp_servers.szcast-files." + "env" + #"_vars=["TC_MCP_0_0"]"#
    private static let headerMapOverride =
        "mcp_servers.szcast-notes." + "env" + #"_http_headers={"X-Api-Key"="TC_MCP_2_0"}"#

    /// The file is the only place Claude's secrets go, and the tool name is what routes back.

    /// Every other server request stays declined, so only a tool call may become a question.

    private static let canUseToolFrame = """
        {"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool",\
        "tool_name":"mcp__files__read","input":{"path":"/tmp"}}}
        """

    /// The consent channel is the SDK's undocumented one; this is all of it szcast speaks.
}

/// `removePersistentDomain` only empties the domain; cfprefsd still leaves the plist on disk.
private func discardSuite(_ name: String, _ defaults: UserDefaults) {
    defaults.removePersistentDomain(forName: name)
    UserDefaults.standard.removeSuite(named: name)
    CFPreferencesAppSynchronize(name as CFString)
    try? FileManager.default.removeItem(
        at: URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Preferences/\(name).plist"))
}

/// A fixed suite name stops cfprefsd accumulating a plist per run.
private func isolatedDefaults(_ name: String) -> UserDefaults {
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

/// Stands in for the Keychain: what a harness saved, read back the way a launch would.
private final class KeptVariables: @unchecked Sendable {
    var values: [InstalledAIKind: [String: String]] = [:]
}

private struct KeychainUnreadable: Error {}
