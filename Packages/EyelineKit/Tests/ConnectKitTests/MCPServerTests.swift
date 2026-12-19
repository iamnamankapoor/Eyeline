import ConnectKit
import Foundation
import ScriptKit
import Testing

@MainActor
@Suite struct ProtocolTests {
    let host = FakeHost()
    var server: MCPServer { MCPServer(host: host, version: "1.0") }

    @Test func legacyInitializeAgreesOnAVersionItSpeaks() {
        let client = Client(server: server, modern: false)
        let (response, status) = client.request("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "c", "version": "1"]])
        #expect(status == 200)
        #expect(response["result"]?["protocolVersion"] == "2025-06-18")
        #expect(response["result"]?["capabilities"]?["tools"] != nil && response["result"]?["capabilities"]?["prompts"] != nil)
        #expect(response["result"]?["serverInfo"]?["name"] == "eyeline")
        let old = client.request("initialize", ["protocolVersion": "2024-11-05", "capabilities": [:]]).response
        #expect(old["result"]?["protocolVersion"] == "2025-11-25", "an unknown version is answered with the newest legacy one")
    }

    @Test func notificationsNeedNoAnswer() {
        let body = JSONValue.object(["jsonrpc": "2.0", "method": "notifications/initialized"]).encoded()
        #expect(server.handle(body, headers: nil) == .accepted)
    }

    @Test func modernDiscoveryListsVersionsAndIdentifiesTheServer() {
        let (response, status) = Client(server: server).request("server/discover")
        let result = response["result"]
        #expect(status == 200)
        #expect(result?["supportedVersions"]?.array?.contains("2026-07-28") == true)
        #expect(result?["resultType"] == "complete")
        #expect(result?["_meta"]?["io.modelcontextprotocol/serverInfo"]?["name"] == "eyeline")
        #expect(result?["capabilities"]?["tools"] != nil)
    }

    @Test func anUnsupportedModernVersionIsRefusedWithTheSupportedList() {
        var body = JSONValue.object([
            "jsonrpc": "2.0", "id": 1, "method": "tools/list",
            "params": ["_meta": ["io.modelcontextprotocol/protocolVersion": "1900-01-01", "io.modelcontextprotocol/clientCapabilities": [:]]],
        ]).encoded()
        var (response, status) = Client(server: server).send(body, headers: HTTPHeaders([("MCP-Protocol-Version", "1900-01-01"), ("Mcp-Method", "tools/list")]))
        #expect(status == 400 && response["error"]?["code"] == -32022)
        #expect(response["error"]?["data"]?["supported"]?.array?.contains("2025-11-25") == true)
        #expect(response["error"]?["data"]?["requested"] == "1900-01-01")

        body = JSONValue.object(["jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": ["_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28"]]]).encoded()
        (response, status) = Client(server: server).send(body, headers: nil)
        #expect(status == 400 && response["error"]?["code"] == -32602, "a modern request without client capabilities is malformed")
    }

    @Test func modernHeadersMustMatchTheBody() {
        let body = JSONValue.object([
            "jsonrpc": "2.0", "id": 7, "method": "tools/call",
            "params": ["name": "list_scripts", "arguments": [:], "_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [:]]],
        ]).encoded()
        let client = Client(server: server)
        let missing = client.send(body, headers: HTTPHeaders([("Mcp-Method", "tools/call"), ("Mcp-Name", "list_scripts")]))
        #expect(missing.status == 400 && missing.response["error"]?["code"] == -32020 && missing.response["id"] == 7)
        let wrongName = client.send(body, headers: HTTPHeaders([("MCP-Protocol-Version", "2026-07-28"), ("Mcp-Method", "tools/call"), ("Mcp-Name", "read_script")]))
        #expect(wrongName.response["error"]?["code"] == -32020)
        let encoded = client.send(body, headers: HTTPHeaders([("MCP-Protocol-Version", "2026-07-28"), ("Mcp-Method", "tools/call"), ("Mcp-Name", "=?base64?\(Data("list_scripts".utf8).base64EncodedString())?=")]))
        #expect(encoded.status == 200 && encoded.response["result"]?["isError"] == false, "a Base64-encoded name is decoded before comparing")
        #expect(client.send(body, headers: nil).status == 200, "stdio has no headers to check")
    }

    @Test func unknownMethodsAndMalformedMessages() {
        let modern = Client(server: server).request("resources/list")
        #expect(modern.status == 404 && modern.response["error"]?["code"] == -32601)
        let legacy = Client(server: server, modern: false).request("resources/list")
        #expect(legacy.status == 200 && legacy.response["error"]?["code"] == -32601)
        let parse = Client(server: server).send(Data("{not json".utf8), headers: nil)
        #expect(parse.status == 400 && parse.response["error"]?["code"] == -32700 && parse.response["id"] == nil)
        let batch = Client(server: server).send(Data("[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}]".utf8), headers: nil)
        #expect(batch.response["error"]?["code"] == -32600)
        let nullID = Client(server: server).send(Data("{\"jsonrpc\":\"2.0\",\"id\":null,\"method\":\"ping\"}".utf8), headers: nil)
        #expect(nullID.response["error"]?["code"] == -32600)
    }

    /// Found by connecting Claude Code on 2026-12-19: it refused a tool list without these two fields.
    @Test func modernListResultsSayHowLongTheyMayBeCached() {
        for method in ["tools/list", "prompts/list"] {
            let result = Client(server: server).request(method).response["result"]
            #expect(result?["ttlMs"] == 300_000, "\(method)")
            #expect(result?["cacheScope"] == "private", "\(method)")
        }
        #expect(Client(server: server).request("ping").response["result"]?["ttlMs"] == nil)
    }

    @Test func legacyResultsCarryNoModernFields() {
        let result = Client(server: server, modern: false).request("tools/list").response["result"]
        #expect(result?["resultType"] == nil && result?["_meta"] == nil)
        #expect(Client(server: server, modern: false).request("ping").response["result"] == [:])
    }

    @Test func everyToolDescribesItself() {
        let tools = Client(server: server).request("tools/list").response["result"]?["tools"]?.array ?? []
        let names = tools.compactMap { $0["name"]?.string }
        #expect(names == ["list_scripts", "read_script", "create_script", "update_script", "update_section", "estimate_duration",
                          "get_writing_guide", "open_in_prompter", "prompter_control", "get_prompter_state"])
        for tool in tools {
            #expect(tool["inputSchema"]?["type"] == "object" && tool["inputSchema"]?["additionalProperties"] == false)
            #expect((tool["description"]?.string?.count ?? 0) > 40)
            #expect(tool["annotations"]?["readOnlyHint"] != nil)
        }
        let update = tools.first { $0["name"] == "update_script" }
        #expect(update?["annotations"]?["destructiveHint"] == true && update?["annotations"]?["idempotentHint"] == true)
        #expect(update?["inputSchema"]?["required"] == ["id"])
        let create = tools.first { $0["name"] == "create_script" }
        #expect(create?["annotations"]?["destructiveHint"] == false)
    }

    @Test func thePromptCarriesTheGuideAndTheMaterial() {
        let client = Client(server: server)
        #expect(client.request("prompts/list").response["result"]?["prompts"]?.array?.first?["name"] == "write_script")
        let text = client.request("prompts/get", ["name": "write_script", "arguments": ["material": "Q3 numbers: up 12%", "minutes": "3"]])
            .response["result"]?["messages"]?.array?.first?["content"]?["text"]?.string ?? ""
        #expect(text.contains("Q3 numbers: up 12%") && text.contains("3 minutes") && text.contains("[text in brackets]"))
    }

    @Test func headersMadeFromABodyPassTheChecks() {
        let body = JSONValue.object([
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": "naïve tool", "_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [:]]],
        ]).encoded()
        let headers = HTTPHeaders(MCPServer.headers(forBody: body))
        #expect(headers["Mcp-Name"]?.hasPrefix("=?base64?") == true)
        let (response, status) = Client(server: server).send(body, headers: headers)
        #expect(status == 200 && response["error"]?["message"] == "Unknown tool: naïve tool", "headers pass, then the tool is unknown")
    }
}

@MainActor
@Suite struct ToolTests {
    let host = FakeHost()
    var client: Client { Client(server: MCPServer(host: host, version: "1.0")) }

    /// Found in a live session on 2026-12-19: a model passes the heading where the section number goes.
    @Test func aSectionCanBeChosenByWordsWhereTheNumberGoes() throws {
        defer { host.cleanUp() }
        let created = client.call("create_script", ["title": "Talk", "body": "# Opening\n\nHello.\n\n# Close\n\nThank you.", "layout": "scroll"])
        let id = try #require(created.structured["id"]?.string)

        let byWords = client.call("update_section", ["id": .string(id), "section": "Close", "body": "Thank you all."])
        #expect(!byWords.isError, "\(byWords.text)")
        #expect(try host.store.load(try #require(try host.store.list().first?.url)).body.hasSuffix("# Close\n\nThank you all."))

        let asText = client.call("update_section", ["id": .string(id), "section": "1", "body": "Good morning."])
        #expect(!asText.isError, "a number sent as text is still a number: \(asText.text)")
        #expect(try host.store.load(try #require(try host.store.list().first?.url)).body.hasPrefix("# Opening\n\nGood morning."))
    }

    @Test func aWholeSessionThroughTheTools() throws {
        defer { host.cleanUp() }
        let body = "# Opening\n\nGood morning. We had a good year.\n\n# Numbers\n\nRevenue grew twelve percent.\n\n# Close\n\nThank you."
        let created = client.call("create_script", ["title": "Board update", "body": .string(body), "layout": "scroll", "targetSeconds": 60])
        #expect(!created.isError, "\(created.text)")
        let id = try #require(created.structured["id"]?.string)
        #expect(created.structured["sections"]?.array?.count == 3)
        #expect(host.saves.map(\.change) == [.created])

        let listed = client.call("list_scripts")
        #expect(listed.structured["scripts"]?.array?.first?["id"]?.string == id)
        #expect(listed.text.contains("Board update"))

        let read = client.call("read_script", ["title": "board update"])
        #expect(read.structured["body"]?.string == body && read.structured["targetSeconds"] == 60)
        #expect(read.text.contains(body), "the text a model reads includes the script")

        let edited = client.call("update_section", ["id": .string(id), "heading": "Numbers", "body": "# Numbers\nRevenue grew 12% and costs fell."])
        #expect(!edited.isError, "\(edited.text)")
        let saved = try host.store.load(try #require(try host.store.list().first?.url))
        #expect(saved.body == "# Opening\n\nGood morning. We had a good year.\n\n# Numbers\n\nRevenue grew 12% and costs fell.\n\n# Close\n\nThank you.")
        #expect(try host.store.history(of: saved.id).count == 1, "the text before the edit is kept as a version")

        let estimate = client.call("estimate_duration", ["id": .string(id)])
        #expect(estimate.structured["words"] == 15 && estimate.structured["estimatedSeconds"] == 6)
        #expect(estimate.structured["wordsForTarget"] == 150 && estimate.structured["wordsToAdd"] == 135)
        #expect(estimate.text.contains("Add about 135 words, to about 150"))

        let opened = client.call("open_in_prompter", ["id": .string(id)])
        #expect(opened.structured["open"] == true && opened.structured["playing"] == false, "the prompter opens paused")
        let jumped = client.call("prompter_control", ["action": "jump", "section": 3])
        #expect(jumped.structured["section"]?["number"] == 3 && host.commands == [.jump(2)])
        #expect(client.call("get_prompter_state").structured["title"] == "Board update")
    }

    @Test func aTakenTitleGetsANumberAndSaysSo() {
        defer { host.cleanUp() }
        _ = client.call("create_script", ["title": "Pitch", "body": "Hello."])
        let second = client.call("create_script", ["title": "Pitch", "body": "Hello again."])
        #expect(second.structured["title"] == "Pitch 2" && second.structured["requestedTitle"] == "Pitch")
        #expect(second.text.contains("already exists, so this one is called “Pitch 2”"))
    }

    @Test func argumentsAreCheckedWithMessagesAModelCanActOn() {
        defer { host.cleanUp() }
        let unknown = client.call("create_script", ["title": "A", "content": "B"])
        #expect(unknown.isError && unknown.text.contains("Unknown argument `content`") && unknown.text.contains("title, body, layout, targetSeconds"))
        let missing = client.call("create_script", ["title": "A"])
        #expect(missing.isError && missing.text.hasPrefix("Missing `body`"))
        let messy = client.call("create_script", ["title": "  Two\nlines\u{0}\there  ", "body": "B"])
        #expect(messy.structured["title"] == "Two lines here", "line breaks and control characters in a title become spaces")
        let hidden = client.call("create_script", ["title": "../.secret", "body": "B"])
        #expect(hidden.isError || hidden.structured["title"]?.string?.contains("/") == false, "a title cannot name a path")
        let layout = client.call("create_script", ["title": "A", "body": "B", "layout": "slides"])
        #expect(layout.isError && layout.text.contains("scroll, cards"))
        let stringNumber = client.call("create_script", ["title": "Timed", "body": "B", "targetSeconds": "90"])
        #expect(!stringNumber.isError && stringNumber.structured["targetSeconds"] == 90, "a number sent as a string is accepted")
        let badID = client.call("read_script", ["id": "not-an-id"])
        #expect(badID.isError && badID.text.contains("list_scripts"))
        let neither = client.call("update_section", ["id": .string(UUID().uuidString), "body": "x"])
        #expect(neither.isError)
        let unknownTool = client.request("tools/call", ["name": "delete_script", "arguments": [:]]).response
        #expect(unknownTool["error"]?["code"] == -32602, "an unknown tool is a protocol error")
    }

    @Test func renamingOntoAnotherScriptIsRefusedAndZeroClearsTheTarget() throws {
        defer { host.cleanUp() }
        _ = client.call("create_script", ["title": "One", "body": "First."])
        let two = client.call("create_script", ["title": "Two", "body": "Second.", "targetSeconds": 30])
        let id = try #require(two.structured["id"])
        let clash = client.call("update_script", ["id": id, "title": "One"])
        #expect(clash.isError && clash.text.contains("already exists"))
        let cleared = client.call("update_script", ["id": id, "targetSeconds": 0, "layout": "cards"])
        #expect(cleared.structured["targetSeconds"] == .null && cleared.structured["layout"] == "cards")
        #expect(cleared.structured["changed"] == ["layout", "targetSeconds"])
        let nothing = client.call("update_script", ["id": id])
        #expect(nothing.isError && nothing.text.hasPrefix("Nothing to change"))
    }

    @Test func whenTheAppCannotBeReachedEveryToolSaysWhy() {
        host.unavailable = "Connect AI tools is off in Eyeline's settings."
        let result = client.call("list_scripts")
        #expect(result.isError && result.text == "Connect AI tools is off in Eyeline's settings.")
        #expect(!client.call("get_writing_guide").isError, "the guide needs no library")
    }

    @Test func thePrompterMustBeOpenToBeControlled() throws {
        defer { host.cleanUp() }
        let closed = client.call("prompter_control", ["action": "play"])
        #expect(closed.isError && closed.text.contains("open_in_prompter"))
        let id = try #require(client.call("create_script", ["title": "Talk", "body": "# A\nOne.\n# B\nTwo."]).structured["id"])
        _ = client.call("open_in_prompter", ["id": id])
        #expect(client.call("prompter_control", ["action": "jump", "section": 9]).isError)
        #expect(client.call("prompter_control", ["action": "back"]).isError, "nothing to go back to yet")
        let played = client.call("prompter_control", ["action": "play"])
        #expect(played.structured["playing"] == true && host.commands == [.play])
    }
}
