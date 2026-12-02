package `in`.iccms.app

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // In-app updater (Section 12.4); the app's own plugin, not a pub package.
        flutterEngine.plugins.add(ApkInstallerPlugin())
    }
}
