package org.rockstudio.litertlm

import android.util.Base64
import com.google.ai.edge.litertlm.Backend
import com.google.ai.edge.litertlm.BenchmarkInfo
import com.google.ai.edge.litertlm.Channel
import com.google.ai.edge.litertlm.Content
import com.google.ai.edge.litertlm.Contents
import com.google.ai.edge.litertlm.Conversation
import com.google.ai.edge.litertlm.ConversationConfig
import com.google.ai.edge.litertlm.Engine
import com.google.ai.edge.litertlm.EngineConfig
import com.google.ai.edge.litertlm.ExecutorStats
import com.google.ai.edge.litertlm.ExperimentalApi
import com.google.ai.edge.litertlm.ExperimentalFlags
import com.google.ai.edge.litertlm.InputData
import com.google.ai.edge.litertlm.LogSeverity
import com.google.ai.edge.litertlm.LoraConfig
import com.google.ai.edge.litertlm.Message
import com.google.ai.edge.litertlm.MessageCallback
import com.google.ai.edge.litertlm.Modality
import com.google.ai.edge.litertlm.ModelInfo
import com.google.ai.edge.litertlm.OpenApiTool
import com.google.ai.edge.litertlm.ResponseFormat
import com.google.ai.edge.litertlm.SamplerConfig
import com.google.ai.edge.litertlm.Session
import com.google.ai.edge.litertlm.SessionConfig
import com.google.ai.edge.litertlm.SpeculativeDecodingConfig
import com.google.ai.edge.litertlm.SpeculativeDecodingMode
import com.google.ai.edge.litertlm.ToolCall
import com.google.ai.edge.litertlm.ToolChoice
import com.google.ai.edge.litertlm.benchmark as runBenchmark
import com.google.ai.edge.litertlm.tool
import org.json.JSONArray
import org.json.JSONObject

object LiteRtLmJniBridge {
    init {
        LiteRtLmJniNativeGuard.install()
    }

    @JvmStatic
    fun createEngine(
        modelPath: String,
        backend: String,
        visionBackend: String,
        audioBackend: String,
        maxNumTokens: Int,
        maxNumImages: Int,
        cacheDir: String,
        speculativeDecodingJson: String,
    ): Engine {
        return Engine(
            EngineConfig(
                modelPath = modelPath,
                backend = backend.takeIf { it.isNotEmpty() }?.let(::parseBackend),
                visionBackend = visionBackend.takeIf { it.isNotEmpty() }?.let(::parseBackend),
                audioBackend = audioBackend.takeIf { it.isNotEmpty() }?.let(::parseBackend),
                maxNumTokens = maxNumTokens.takeUnless { it == Int.MIN_VALUE },
                maxNumImages = maxNumImages.takeUnless { it == Int.MIN_VALUE },
                cacheDir = cacheDir.takeIf { it.isNotEmpty() },
                speculativeDecodingConfig = speculativeDecodingJson.takeIf { it.isNotEmpty() }
                    ?.let { parseSpeculation(JSONObject(it)) },
            ),
        )
    }

    @JvmStatic
    fun loadModelInfo(modelPath: String): String {
        return ModelInfo.from(modelPath).use { info ->
            val llm = info as? ModelInfo.Llm
            val inputs = info.inputModalities()
            JSONObject().apply {
                put("modelType", info.modelType.value)
                put("minRuntimeVersion", info.minRuntimeVersion())
                put("maxContextTokens", info.maxContextTokens().takeIf { it > 0 })
                put("isDynamicContext", info.isDynamicContext())
                put("maxVisionTokenBudget", info.maxVisionTokenBudget().takeIf { it >= 0 })
                put("hasSpeculativeDecodingSupport", llm?.hasSpeculativeDecodingSupport() == true)
                put("supportsThinking", llm?.supportsThinking() == true)
                put("supportsFunctionCalling", llm?.supportsFunctionCalling() == true)
                llm?.defaultSamplerParams()?.let { sampler ->
                    put("defaultSamplerParams", JSONObject().apply {
                        put("type", sampler.type)
                        put("topK", sampler.topK)
                        put("topP", sampler.topP.toDouble())
                        put("temperature", sampler.temperature.toDouble())
                    })
                }
                fun addBackends(modality: Modality) {
                    put(modality.name.lowercase(), JSONArray(info.supportedBackends(modality).map { it.value }))
                }
                if (inputs.text) addBackends(Modality.TEXT)
                if (inputs.vision) addBackends(Modality.VISION)
                if (inputs.audio) addBackends(Modality.AUDIO)
                if (inputs.video) addBackends(Modality.VIDEO)
            }.toString()
        }
    }

    @JvmStatic
    @OptIn(ExperimentalApi::class)
    fun benchmark(
        modelPath: String,
        backend: String,
        prefillTokens: Int,
        decodeTokens: Int,
        cacheDir: String,
    ): String {
        return benchmarkInfoToJson(
            runBenchmark(
                modelPath = modelPath,
                backend = parseBackend(backend),
                prefillTokens = prefillTokens,
                decodeTokens = decodeTokens,
                cacheDir = cacheDir.takeIf { it.isNotEmpty() },
            ),
        )
    }

    @JvmStatic
    fun initializeEngine(engine: Engine) {
        engine.initialize()
    }

    @JvmStatic
    fun createConversation(engine: Engine, configJson: String): Conversation {
        return engine.createConversation(parseConversationConfig(configJson))
    }

    @JvmStatic
    fun createSession(engine: Engine, configJson: String): Session {
        return engine.createSession(parseSessionConfig(configJson))
    }

    @JvmStatic
    fun cloneConversation(conversation: Conversation): Conversation = conversation.clone()

    @JvmStatic
    fun cloneSession(session: Session): Session = session.clone()

    @JvmStatic
    fun sendMessage(
        conversation: Conversation,
        messageJson: String,
        optionsJson: String,
    ): String {
        val options = JSONObject(optionsJson)
        val response = conversation.sendMessage(
            message = parseMessage(JSONObject(messageJson)),
            extraContext = parseMap(options.optJSONObject("extraContext")),
            maxOutputToken = options.optIntOrNull("maxOutputTokens"),
            toolChoice = parseToolChoice(options.opt("toolChoice")),
            responseFormat = parseResponseFormat(options),
        )
        return messageToJson(response)
    }

    @JvmStatic
    fun sendMessageStream(
        conversation: Conversation,
        messageJson: String,
        optionsJson: String,
        callback: MessageCallback,
    ) {
        val options = JSONObject(optionsJson)
        conversation.sendMessageStream(
            message = parseMessage(JSONObject(messageJson)),
            callback = callback,
            extraContext = parseMap(options.optJSONObject("extraContext")),
            maxOutputToken = options.optIntOrNull("maxOutputTokens"),
            toolChoice = parseToolChoice(options.opt("toolChoice")),
            responseFormat = parseResponseFormat(options),
        )
    }

    private fun parseToolChoice(value: Any?): ToolChoice? = when (value) {
        null -> null
        "auto" -> ToolChoice.Auto
        "none" -> ToolChoice.None
        "required" -> ToolChoice.Required
        is JSONObject -> when (value.getString("type")) {
            "function" -> ToolChoice.ForcedFunction(value.getJSONObject("function").getString("name"))
            "allowed_tools" -> {
                val allowed = value.getJSONObject("allowed_tools")
                val tools = allowed.getJSONArray("tools")
                ToolChoice.AllowedTools(
                    names = List(tools.length()) {
                        tools.getJSONObject(it).getJSONObject("function").getString("name")
                    },
                    required = allowed.getString("mode") == "required",
                )
            }
            else -> throw IllegalArgumentException("Unknown tool choice type.")
        }
        else -> throw IllegalArgumentException("Unknown tool choice.")
    }

    private fun parseResponseFormat(options: JSONObject): ResponseFormat? =
        when (options.optIntOrNull("constraintType")) {
            null -> null
            1 -> ResponseFormat.regex(options.getString("constraint"))
            2 -> ResponseFormat.json(options.getString("constraint"))
            else -> throw IllegalArgumentException("Unknown response format.")
        }

    @JvmStatic
    fun runSessionPrefill(session: Session, inputDataJson: String) {
        session.runPrefill(parseInputDataList(inputDataJson))
    }

    @JvmStatic
    fun runSessionDecode(session: Session): String {
        return session.runDecode()
    }

    @JvmStatic
    fun generateSessionContent(session: Session, inputDataJson: String): String {
        return session.generateContent(parseInputDataList(inputDataJson))
    }

    @JvmStatic
    fun generateSessionContentStream(
        session: Session,
        inputDataJson: String,
        callback: com.google.ai.edge.litertlm.ResponseCallback,
    ) {
        session.generateContentStream(parseInputDataList(inputDataJson), callback)
    }

    @JvmStatic
    fun cancelSession(session: Session) {
        session.cancelProcess()
    }

    @JvmStatic
    fun messageToJson(message: Message): String {
        return JSONObject().apply {
            put("role", message.role.value)
            put("finish_reason", message.finishReason)
            put("executor_stats", message.executorStats?.let(::statsToJson))
            if (message.contents.contents.isNotEmpty()) {
                put("content", contentsToJson(message.contents))
            }
            if (message.toolCalls.isNotEmpty()) {
                put("tool_calls", JSONArray().apply {
                    for (toolCall in message.toolCalls) put(toolCallToJson(toolCall))
                })
            }
            if (message.channels.isNotEmpty()) {
                put("channels", JSONObject(message.channels))
            }
        }.toString()
    }

    private fun statsToJson(stats: ExecutorStats): JSONObject = JSONObject().apply {
        put("module_name", stats.moduleName)
        put("metrics", JSONObject(stats.metrics))
        put("latencies_us", JSONObject(stats.latenciesInMicroseconds))
        put("substats", JSONArray(stats.substats.map(::statsToJson)))
    }

    @JvmStatic
    fun cancelConversation(conversation: Conversation) {
        conversation.cancelProcess()
    }

    @JvmStatic
    fun getTokenCount(conversation: Conversation): Int {
        return conversation.getTokenCount()
    }

    @JvmStatic
    @OptIn(ExperimentalApi::class)
    fun getBenchmarkInfo(conversation: Conversation): String {
        return benchmarkInfoToJson(conversation.getBenchmarkInfo())
    }

    private fun benchmarkInfoToJson(benchmarkInfo: BenchmarkInfo): String {
        return JSONObject().apply {
            put("initTimeInSecond", benchmarkInfo.initTimeInSecond)
            put("initToFirstTokenTimeInSecond", benchmarkInfo.initToFirstTokenTimeInSecond)
            put("maxNumTokens", benchmarkInfo.maxNumTokens)
            put("timeToFirstTokenInSecond", benchmarkInfo.timeToFirstTokenInSecond)
            put("lastPrefillTokenCount", benchmarkInfo.lastPrefillTokenCount)
            put("lastDecodeTokenCount", benchmarkInfo.lastDecodeTokenCount)
            put("lastPrefillTokensPerSecond", benchmarkInfo.lastPrefillTokensPerSecond)
            put("lastDecodeTokensPerSecond", benchmarkInfo.lastDecodeTokensPerSecond)
        }.toString()
    }

    @JvmStatic
    @OptIn(ExperimentalApi::class)
    fun renderMessageToString(conversation: Conversation, messageJson: String): String {
        return conversation.renderMessageIntoString(parseMessage(JSONObject(messageJson)))
    }

    @JvmStatic
    @OptIn(ExperimentalApi::class)
    fun renderPreface(conversation: Conversation): String {
        return conversation.renderPrefaceIntoString()
    }

    @JvmStatic
    fun deleteConversation(conversation: Conversation) {
        conversation.close()
    }

    @JvmStatic
    fun deleteSession(session: Session) {
        session.close()
    }

    @JvmStatic
    fun deleteEngine(engine: Engine) {
        if (engine.isInitialized()) {
            engine.close()
        }
    }

    @JvmStatic
    fun setMinimumLogLevel(level: Int) {
        Engine.setNativeMinLogSeverity(
            when {
                level <= 0 -> LogSeverity.VERBOSE
                level == 1 -> LogSeverity.DEBUG
                level == 2 -> LogSeverity.INFO
                level == 3 -> LogSeverity.WARNING
                level == 4 -> LogSeverity.ERROR
                level == 5 -> LogSeverity.FATAL
                else -> LogSeverity.INFINITY
            },
        )
    }

    @JvmStatic
    @OptIn(ExperimentalApi::class)
    fun getEnableBenchmark(): Int {
        return if (ExperimentalFlags.enableBenchmark) 1 else 0
    }

    @JvmStatic
    @OptIn(ExperimentalApi::class)
    fun setEnableBenchmark(value: Int) {
        ExperimentalFlags.enableBenchmark = value != 0
    }

    @JvmStatic
    @OptIn(ExperimentalApi::class)
    fun getEnableConversationConstrainedDecoding(): Int {
        return if (ExperimentalFlags.enableConversationConstrainedDecoding) 1 else 0
    }

    @JvmStatic
    @OptIn(ExperimentalApi::class)
    fun setEnableConversationConstrainedDecoding(value: Int) {
        ExperimentalFlags.enableConversationConstrainedDecoding = value != 0
    }

    @JvmStatic
    @OptIn(ExperimentalApi::class)
    fun getFilterChannelContentFromKvCache(): Int? {
        return ExperimentalFlags.filterChannelContentFromKvCache?.let { if (it) 1 else 0 }
    }

    @JvmStatic
    @OptIn(ExperimentalApi::class)
    fun setFilterChannelContentFromKvCache(value: Int?) {
        ExperimentalFlags.filterChannelContentFromKvCache = value?.let { it != 0 }
    }

    @JvmStatic
    @OptIn(ExperimentalApi::class)
    fun getVisualTokenBudget(): Int? {
        return ExperimentalFlags.visualTokenBudget
    }

    @JvmStatic
    @OptIn(ExperimentalApi::class)
    fun setVisualTokenBudget(value: Int?) {
        ExperimentalFlags.visualTokenBudget = value
    }

    private fun parseBackend(value: String): Backend {
        val json = JSONObject(value)
        return parseBackend(
            json.getString("name"),
            json.optInt("threadCount", Int.MIN_VALUE).takeUnless { it == Int.MIN_VALUE },
            json.optString("nativeLibraryDir").takeIf { it.isNotEmpty() },
        )
    }

    private fun parseBackend(name: String, threadCount: Int?, nativeLibraryDir: String?): Backend {
        return when (name.lowercase()) {
            "gpu" -> Backend.GPU()
            "npu" -> Backend.NPU(nativeLibraryDir ?: "")
            else -> Backend.CPU(threadCount)
        }
    }

    private fun parseConversationConfig(configJson: String): ConversationConfig {
        val json = JSONObject(configJson.ifBlank { "{}" })
        val systemMessage = json.optJSONObject("systemMessage")
        return ConversationConfig(
            systemInstruction = systemMessage?.let { parseMessage(it).contents },
            initialMessages = parseMessages(json.optJSONArray("initialMessages")),
            tools = parseTools(json.optJSONArray("tools")),
            extraContext = parseMap(json.optJSONObject("extraContext")),
            samplerConfig = json.optJSONObject("samplerConfig")?.let(::parseSamplerConfig),
            loraConfig = parseLoraConfig(json.optJSONObject("loraConfig")),
            speculativeDecodingConfig = json.optJSONObject("speculativeDecodingConfig")?.let(::parseSpeculation),
            chatTemplate = if (json.has("chatTemplate")) json.getString("chatTemplate") else null,
            enableResponseFormat = json.optBoolean("enableResponseFormat"),
            automaticToolCalling = false,
            channels = parseChannels(json.optJSONArray("channels")),
            maxOutputToken = json.optIntOrNull("maxOutputTokens"),
        )
    }

    private fun parseSessionConfig(configJson: String): SessionConfig {
        val json = JSONObject(configJson.ifBlank { "{}" })
        return SessionConfig(
            samplerConfig = json.optJSONObject("samplerConfig")?.let(::parseSamplerConfig),
            loraConfig = parseLoraConfig(json.optJSONObject("loraConfig")),
            speculativeDecodingConfig = json.optJSONObject("speculativeDecodingConfig")?.let(::parseSpeculation),
            maxOutputTokens = json.optIntOrNull("maxOutputTokens"),
            applyPromptTemplate = if (json.has("applyPromptTemplateInSession")) {
                json.getBoolean("applyPromptTemplateInSession")
            } else null,
        )
    }

    private fun JSONObject.optIntOrNull(key: String): Int? =
        if (has(key)) getInt(key) else null

    private fun parseSpeculation(json: JSONObject) = SpeculativeDecodingConfig(
        mode = json.optIntOrNull("mode")?.let { mode ->
            SpeculativeDecodingMode.entries.first { it.value == mode }
        },
        lenience = if (json.has("lenience")) json.getDouble("lenience").toFloat() else null,
    )

    private fun parseLoraConfig(json: JSONObject?): LoraConfig? {
        if (json == null) return null
        val loraPath = json.optString("loraPath").takeIf { it.isNotEmpty() }
        val audioLoraPath = json.optString("audioLoraPath").takeIf { it.isNotEmpty() }
        return if (loraPath != null || audioLoraPath != null) {
            LoraConfig(loraPath = loraPath, audioLoraPath = audioLoraPath)
        } else {
            null
        }
    }

    private fun parseChannels(json: JSONArray?): List<Channel>? {
        if (json == null) return null
        return buildList {
            for (index in 0 until json.length()) {
                val channel = json.getJSONObject(index)
                add(
                    Channel(
                        channelName = channel.getString("channel_name"),
                        start = channel.getString("start"),
                        end = channel.getString("end"),
                    ),
                )
            }
        }
    }

    private fun parseTools(json: JSONArray?): List<com.google.ai.edge.litertlm.ToolProvider> {
        if (json == null) return emptyList()
        return buildList {
            for (index in 0 until json.length()) {
                val wrapper = json.getJSONObject(index)
                val function = wrapper.optJSONObject("function") ?: wrapper
                add(tool(object : OpenApiTool {
                    override fun getToolDescriptionJsonString(): String = function.toString()

                    override fun execute(paramsJsonString: String): String =
                        JSONObject(mapOf("error" to "Dart tool execution is not automatic.")).toString()
                }))
            }
        }
    }

    private fun parseSamplerConfig(json: JSONObject): SamplerConfig {
        return SamplerConfig(
            topK = json.getInt("topK"),
            topP = json.getDouble("topP"),
            temperature = json.getDouble("temperature"),
            seed = json.optInt("seed", 0),
        )
    }

    private fun parseMessages(json: JSONArray?): List<Message> {
        if (json == null) return emptyList()
        return buildList {
            for (index in 0 until json.length()) {
                add(parseMessage(json.getJSONObject(index)))
            }
        }
    }

    private fun parseInputDataList(jsonString: String): List<InputData> {
        if (jsonString.isBlank()) return emptyList()
        val json = JSONArray(jsonString)
        return buildList {
            for (index in 0 until json.length()) {
                add(parseInputData(json.getJSONObject(index)))
            }
        }
    }

    private fun parseInputData(json: JSONObject): InputData {
        return when (json.optString("type")) {
            "text" -> InputData.Text(json.optString("text"))
            "image" -> InputData.Image(Base64.decode(json.getString("blob"), Base64.DEFAULT))
            "audio" -> InputData.Audio(Base64.decode(json.getString("blob"), Base64.DEFAULT))
            else -> InputData.Text(json.toString())
        }
    }

    private fun parseMessage(json: JSONObject): Message {
        val contents = parseContents(json.opt("content"))
        val toolCalls = parseToolCalls(json.optJSONArray("tool_calls"))
        val channels = parseStringMap(json.optJSONObject("channels"))
        return when (json.optString("role", "user")) {
            "system" -> Message.system(contents)
            "tool" -> Message.tool(contents)
            "model", "assistant" -> Message.model(contents, toolCalls, channels)
            else -> Message.user(contents)
        }
    }

    private fun parseContents(value: Any?): Contents {
        return when (value) {
            null, JSONObject.NULL -> Contents.of(emptyList())
            is String -> Contents.of(value)
            is JSONObject -> Contents.of(listOf(parseContent(value)))
            is JSONArray -> Contents.of(buildList {
                for (index in 0 until value.length()) {
                    add(parseContent(value.getJSONObject(index)))
                }
            })
            else -> Contents.of(value.toString())
        }
    }

    private fun parseContent(json: JSONObject): Content {
        return when (json.optString("type")) {
            "text" -> Content.Text(json.optString("text"))
            "image" -> if (json.has("blob")) {
                Content.ImageBytes(Base64.decode(json.getString("blob"), Base64.DEFAULT))
            } else {
                Content.ImageFile(json.optString("path"))
            }
            "audio" -> if (json.has("blob")) {
                Content.AudioBytes(Base64.decode(json.getString("blob"), Base64.DEFAULT))
            } else {
                Content.AudioFile(json.optString("path"))
            }
            "tool_response" -> Content.ToolResponse(
                name = json.optString("name"),
                response = jsonToValue(json.opt("response")),
            )
            else -> Content.Text(json.toString())
        }
    }

    private fun parseToolCalls(json: JSONArray?): List<ToolCall> {
        if (json == null) return emptyList()
        return buildList {
            for (index in 0 until json.length()) {
                val function = json.getJSONObject(index).optJSONObject("function") ?: continue
                add(ToolCall(function.optString("name"), parseMap(function.optJSONObject("arguments"))))
            }
        }
    }

    private fun parseMap(json: JSONObject?): Map<String, Any> {
        if (json == null) return emptyMap()
        return buildMap {
            for (key in json.keys()) {
                val value = jsonToValue(json.get(key))
                if (value != null) put(key, value)
            }
        }
    }

    private fun parseStringMap(json: JSONObject?): Map<String, String> {
        if (json == null) return emptyMap()
        return buildMap {
            for (key in json.keys()) {
                put(key, json.optString(key))
            }
        }
    }

    private fun jsonToValue(value: Any?): Any? {
        return when (value) {
            null, JSONObject.NULL -> null
            is JSONObject -> parseMap(value)
            is JSONArray -> buildList {
                for (index in 0 until value.length()) add(jsonToValue(value.get(index)))
            }
            else -> value
        }
    }

    private fun contentsToJson(contents: Contents): JSONArray {
        return JSONArray().apply {
            for (content in contents.contents) put(contentToJson(content))
        }
    }

    private fun contentToJson(content: Content): JSONObject {
        return when (content) {
            is Content.Text -> JSONObject(mapOf("type" to "text", "text" to content.text))
            is Content.ImageBytes -> JSONObject(
                mapOf("type" to "image", "blob" to Base64.encodeToString(content.bytes, Base64.NO_WRAP)),
            )
            is Content.ImageFile -> JSONObject(mapOf("type" to "image", "path" to content.absolutePath))
            is Content.AudioBytes -> JSONObject(
                mapOf("type" to "audio", "blob" to Base64.encodeToString(content.bytes, Base64.NO_WRAP)),
            )
            is Content.AudioFile -> JSONObject(mapOf("type" to "audio", "path" to content.absolutePath))
            is Content.VideoFrames -> throw UnsupportedOperationException(
                "Video frames are not supported by the Dart message API.",
            )
            is Content.ToolResponse -> JSONObject().apply {
                put("type", "tool_response")
                put("name", content.name)
                put("response", toJsonValue(content.response))
            }
        }
    }

    private fun toolCallToJson(toolCall: ToolCall): JSONObject {
        return JSONObject().apply {
            put("type", "function")
            put("function", JSONObject().apply {
                put("name", toolCall.name)
                put("arguments", toJsonValue(toolCall.arguments))
            })
        }
    }

    private fun toJsonValue(value: Any?): Any? {
        return when (value) {
            null -> JSONObject.NULL
            is Map<*, *> -> JSONObject().apply {
                for ((key, item) in value) put(key.toString(), toJsonValue(item))
            }
            is Iterable<*> -> JSONArray().apply {
                for (item in value) put(toJsonValue(item))
            }
            else -> value
        }
    }
}