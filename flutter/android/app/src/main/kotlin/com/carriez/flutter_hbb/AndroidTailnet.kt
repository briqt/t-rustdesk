package com.carriez.flutter_hbb

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.os.Build
import android.os.Handler
import android.os.Looper
import ffi.FFI
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.NetworkInterface
import java.net.URI
import java.util.Collections
import java.util.concurrent.Executors

class AndroidTailnet(private val context: Context) {
    private val prefs = context.getSharedPreferences("tailnet", Context.MODE_PRIVATE)
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private var watching = false
    private var startupError: String? = null
    private val callback = object : ConnectivityManager.NetworkCallback() {
        private fun update() { worker.execute { if (watching) runCatching { network() } } }
        override fun onAvailable(network: Network) = update()
        override fun onLost(network: Network) = update()
        override fun onLinkPropertiesChanged(network: Network, props: LinkProperties) = update()
    }

    private fun request(op: String, data: JSONObject = JSONObject()): JSONObject {
        val r = JSONObject(FFI.tailnetCommand(data.put("op", op).toString()))
        if (r.has("error")) error(r.getString("error"))
        return r
    }

    private fun network() {
        val interfaces = JSONArray()
        for (i in Collections.list(NetworkInterface.getNetworkInterfaces())) {
            val addresses = JSONArray()
            for (a in i.interfaceAddresses) {
                val ip = a.address?.hostAddress?.substringBefore('%') ?: continue
                addresses.put("$ip/${a.networkPrefixLength}")
            }
            var flags = 0
            if (i.isUp) flags = flags or 1
            if (i.isLoopback) flags = flags or 4
            if (i.isPointToPoint) flags = flags or 8
            if (i.supportsMulticast()) flags = flags or 16
            interfaces.put(JSONObject().put("index", i.index).put("name", i.name)
                .put("mtu", runCatching { i.mtu }.getOrDefault(0)).put("flags", flags).put("addresses", addresses))
        }
        request("network", JSONObject().put("interfaces", interfaces)
            .put("default", cm.getLinkProperties(cm.activeNetwork)?.interfaceName ?: ""))
    }

    private fun start(control: String = prefs.getString("control", "").orEmpty(), authKey: String = "") {
        network()
        if (!watching) {
            cm.registerDefaultNetworkCallback(callback)
            watching = true
        }
        val model = Build.MODEL.lowercase().replace(Regex("[^a-z0-9]+"), "-").trim('-').take(48)
        val dir = File(context.noBackupFilesDir, "tailnet").absolutePath
        request("start", JSONObject().put("dir", dir).put("host", "t-rustdesk-${model.ifEmpty { "android" }}")
            .put("key", TailnetKey.load(context)).put("controlURL", control).put("authKey", authKey))
        startupError = null
    }

    // Releases t1–t3 used one preference for both the live node and startup.
    private val configured get() = prefs.contains("control") || prefs.contains("enabled")
    private val autoConnect get() = prefs.getBoolean("autoConnect", prefs.getBoolean("enabled", true))
    private val server get() = prefs.getString("control", "").orEmpty()
    private var active = false

    private fun connect(control: String = server, authKey: String = "") {
        FFI.setTailnetEnabled(true)
        try {
            start(control, authKey)
            active = true
        } catch (e: Exception) {
            disconnect()
            startupError = e.localizedMessage
            throw e
        }
    }

    private fun disconnect() {
        try {
            request("stop")
        } finally {
            active = false
            FFI.setTailnetEnabled(false)
            if (watching) cm.unregisterNetworkCallback(callback)
            watching = false
            startupError = null
        }
    }

    fun restore() {
        if (configured && autoConnect) {
            FFI.setTailnetEnabled(true)
            worker.execute { runCatching { connect() } }
        }
    }

    private fun saveAndConnect(control: String, authKey: String) {
        if (control.isNotEmpty()) {
            val uri = URI(control)
            require(uri.scheme.equals("https", ignoreCase = true) && !uri.host.isNullOrBlank()
                && uri.rawUserInfo == null && uri.rawQuery == null && uri.rawFragment == null) {
                "Enter a valid HTTPS server address"
            }
        }
        if (active && (server != control || authKey.isNotEmpty())) disconnect()
        prefs.edit().putString("control", control).apply()
        if (!active) connect(control, authKey)
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        val op = call.argument<String>("op") ?: "status"
        worker.execute {
            try {
                when (op) {
                    "save" -> saveAndConnect(call.argument<String>("control").orEmpty().trim().trimEnd('/'),
                        call.argument<String>("authKey").orEmpty().trim())
                    "connect" -> if (!active) connect() else Unit
                    "disconnect" -> disconnect()
                    "autoConnect" -> prefs.edit().putBoolean("autoConnect", call.argument<Boolean>("value") == true).apply()
                    "login", "logout" -> request(op)
                    "status" -> {}
                    else -> error("Unknown Tailscale command")
                }
                val state = request("status").put("active", active).put("configured", configured)
                    .put("autoConnect", autoConnect).put("control", server)
                startupError?.let { state.put("error", it) }
                main.post { result.success(state.toString()) }
            } catch (e: Exception) {
                main.post { result.error("TAILNET", e.localizedMessage, null) }
            }
        }
    }
}
