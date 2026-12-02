package `in`.iccms.app

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.net.Uri
import android.os.Build
import android.os.StatFs
import android.provider.Settings
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executors

/**
 * In-app updates (Section 12.4). Android always shows its own confirmation: no silent install is
 * possible and none is attempted. Same package + same signing key = the app updates in place.
 *
 * Methods (channel in.iccms.app/apk_installer):
 *   abi() → primary ABI · freeBytes(path) · inspect(path) → package / versionCode / signing cert of
 *   the APK and of this app · canRequestInstalls() · openInstallSettings() · install(path)
 * Events (in.iccms.app/apk_installer/events): {status: pendingUserAction|success|failure|aborted, message?}
 */
class ApkInstallerPlugin : FlutterPlugin, MethodChannel.MethodCallHandler, EventChannel.StreamHandler, ActivityAware {
    private lateinit var context: Context
    private lateinit var methods: MethodChannel
    private lateinit var events: EventChannel
    private var sink: EventChannel.EventSink? = null
    private var activity: Activity? = null
    private var receiver: BroadcastReceiver? = null
    private val io = Executors.newSingleThreadExecutor()

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        methods = MethodChannel(binding.binaryMessenger, "in.iccms.app/apk_installer").also { it.setMethodCallHandler(this) }
        events = EventChannel(binding.binaryMessenger, "in.iccms.app/apk_installer/events").also { it.setStreamHandler(this) }
        val r = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context, intent: Intent) = onStatus(intent)
        }
        // Not exported: the PackageInstaller's PendingIntent is sent with this app's identity.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(r, IntentFilter(ACTION_STATUS), Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            context.registerReceiver(r, IntentFilter(ACTION_STATUS))
        }
        receiver = r
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methods.setMethodCallHandler(null)
        events.setStreamHandler(null)
        receiver?.let { runCatching { context.unregisterReceiver(it) } }
        receiver = null
        io.shutdown()
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) { activity = binding.activity }
    override fun onDetachedFromActivityForConfigChanges() { activity = null }
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) { activity = binding.activity }
    override fun onDetachedFromActivity() { activity = null }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { sink = events }
    override fun onCancel(arguments: Any?) { sink = null }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "abi" -> result.success(Build.SUPPORTED_ABIS.firstOrNull())
            "freeBytes" -> result.success(StatFs(call.argument<String>("path") ?: context.filesDir.path).availableBytes)
            "canRequestInstalls" -> result.success(context.packageManager.canRequestPackageInstalls())
            "openInstallSettings" -> {
                val i = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}"))
                start(i)
                result.success(null)
            }
            "inspect" -> background(result) { inspect(call.argument<String>("path")!!) }
            "install" -> background(result) { install(call.argument<String>("path")!!) }
            else -> result.notImplemented()
        }
    }

    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        io.execute {
            val r = runCatching(work)
            activity?.runOnUiThread { deliver(result, r) } ?: android.os.Handler(context.mainLooper).post { deliver(result, r) }
        }
    }

    private fun deliver(result: MethodChannel.Result, r: Result<Any?>) =
        r.fold({ result.success(it) }, { result.error("APK_INSTALLER", it.message ?: it.javaClass.simpleName, null) })

    /** What the APK is and who signed it, next to this app's own values (Section 12.4 checks run in Dart). */
    private fun inspect(path: String): Map<String, Any?> {
        val pm = context.packageManager
        val archive = archiveInfo(pm, path) ?: return mapOf("readable" to false)
        val own = installedInfo(pm)
        return mapOf(
            "readable" to true,
            "packageName" to archive.packageName,
            "versionCode" to versionCode(archive),
            "certSha256" to signers(archive).map(::sha256),
            "ownPackage" to context.packageName,
            "installedVersionCode" to versionCode(own),
            "installedCertSha256" to signers(own).map(::sha256),
        )
    }

    @Suppress("DEPRECATION")
    private fun archiveInfo(pm: PackageManager, path: String): PackageInfo? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            pm.getPackageArchiveInfo(path, PackageManager.GET_SIGNING_CERTIFICATES)?.let { if (it.signingInfo != null) return it }
        }
        return pm.getPackageArchiveInfo(path, PackageManager.GET_SIGNATURES)
    }

    @Suppress("DEPRECATION")
    private fun installedInfo(pm: PackageManager): PackageInfo =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            pm.getPackageInfo(context.packageName, PackageManager.GET_SIGNING_CERTIFICATES)
        } else {
            pm.getPackageInfo(context.packageName, PackageManager.GET_SIGNATURES)
        }

    @Suppress("DEPRECATION")
    private fun signers(info: PackageInfo): List<Signature> {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.signingInfo?.let { si -> return si.apkContentsSigners?.toList().orEmpty() }
        }
        return info.signatures?.toList().orEmpty()
    }

    @Suppress("DEPRECATION")
    private fun versionCode(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode else info.versionCode.toLong()

    private fun sha256(sig: Signature): String =
        MessageDigest.getInstance("SHA-256").digest(sig.toByteArray()).joinToString("") { "%02x".format(it) }

    /** PackageInstaller session (MODE_FULL_INSTALL); the result arrives as a broadcast → [onStatus]. */
    private fun install(path: String): Int {
        val file = File(path)
        val installer = context.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
            setAppPackageName(context.packageName)
            setSize(file.length())
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED)
        }
        val id = installer.createSession(params)
        installer.openSession(id).use { session ->
            file.inputStream().use { input ->
                session.openWrite("base.apk", 0, file.length()).use { out ->
                    input.copyTo(out, 1 shl 16)
                    session.fsync(out)
                }
            }
            // Explicit (package set) and mutable: the installer fills in the status extras.
            val intent = Intent(ACTION_STATUS).setPackage(context.packageName)
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0)
            session.commit(PendingIntent.getBroadcast(context, id, intent, flags).intentSender)
        }
        return id
    }

    private fun onStatus(intent: Intent) {
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
        when (status) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                @Suppress("DEPRECATION")
                val confirm = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                } else {
                    intent.getParcelableExtra(Intent.EXTRA_INTENT)
                }
                if (confirm != null) start(confirm)
                emit("pendingUserAction", null)
            }
            PackageInstaller.STATUS_SUCCESS -> emit("success", null)
            PackageInstaller.STATUS_FAILURE_ABORTED -> emit("aborted", message)
            else -> emit("failure", "$status: ${message ?: "install failed"}")
        }
    }

    private fun start(intent: Intent) {
        val a = activity
        if (a != null) a.startActivity(intent) else context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    private fun emit(status: String, message: String?) {
        val payload = mapOf("status" to status, "message" to message)
        val post = Runnable { sink?.success(payload) }
        activity?.runOnUiThread(post) ?: android.os.Handler(context.mainLooper).post(post)
    }

    companion object {
        private const val ACTION_STATUS = "in.iccms.app.APK_INSTALL_STATUS"
    }
}
