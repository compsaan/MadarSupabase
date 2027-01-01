package com.compsaan.madar.admin

import android.Manifest
import android.annotation.SuppressLint
import android.app.DownloadManager
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.media.MediaScannerConnection
import android.provider.MediaStore
import android.provider.Settings
import android.util.Base64
import android.content.res.ColorStateList
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.webkit.JavascriptInterface
import android.webkit.JsResult
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import android.widget.Toast
import androidx.activity.OnBackPressedCallback
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.fragment.app.FragmentActivity
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import com.google.firebase.messaging.FirebaseMessaging
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executor

// Madar admin app: separate from the customer platform, password-only
// sign-in (server-verified), fingerprint lock over the saved session,
// immediate push for new money requests once Firebase is registered
// for this package. Nothing administrative lives in the customer app.
class MainActivity : FragmentActivity() {

    private lateinit var webView: WebView
    private lateinit var lockView: LinearLayout
    private lateinit var offlineView: LinearLayout
    private lateinit var loadingView: LinearLayout
    private var loadTimedOut = false
    private var unlocked = false
    private var wentToBackground = false
    private var promptShowing = false
    private var pageLoaded = false
    private var openRequestsOnLoad = false
    private var pagePainted = false
    private var loadGeneration = 0
    private var updateChecked = false
    @Volatile private var updateCheckDone = false
    @Volatile private var updateCheckStartedAt = 0L
    private var lastBackPress = 0L
    private var updateProgress: ProgressBar? = null
    private var updateStatus: TextView? = null
    private var updateActionButton: Button? = null
    private var updateDownloading = false
    private var updateDownloadId = -1L
    private val updateHandler = Handler(Looper.getMainLooper())

    // Cache-busting URL so the WebView always fetches the live admin
    // page, never a stored copy with old broken code.
    private fun wantsRequests(intent: android.content.Intent?): Boolean =
        intent?.getBooleanExtra(AdminMessagingService.EXTRA_OPEN_REQUESTS, false) == true ||
            intent?.getStringExtra("link") == "admin-requests"

    private fun openRequests() {
        if (!::webView.isInitialized) { openRequestsOnLoad = true; return }
        webView.evaluateJavascript(
            "window.__madarOpenRequests && window.__madarOpenRequests()", null)
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (wantsRequests(intent)) openRequests()
    }

    private fun freshAdminUrl(): String = ADMIN_URL + "?t=" + System.currentTimeMillis()

    private fun prefs() = getSharedPreferences("madar_admin_store", Context.MODE_PRIVATE)
    private fun savedToken(): String = prefs().getString("admin_token", "") ?: ""

    inner class AdminBridge {
        @JavascriptInterface fun getToken(): String = savedToken()
        @JavascriptInterface fun saveToken(token: String) {
            prefs().edit().putString("admin_token", token).apply()
            runOnUiThread { unlocked = true; lockView.visibility = View.GONE }
        }
        @JavascriptInterface fun clearToken() {
            prefs().edit().remove("admin_token").apply()
        }
        @JavascriptInterface fun getPushToken(): String =
            prefs().getString("push_token", "") ?: ""

        // Save a KYC document image (data URL from the admin page)
        // into the phone gallery under Pictures/Madar.
        @JavascriptInterface fun saveImage(dataUrl: String, fileName: String): Boolean {
            return try {
                val base64 = dataUrl.substringAfter("base64,", "")
                if (base64.isEmpty()) return false
                val bytes = Base64.decode(base64, Base64.DEFAULT)
                val mime = Regex("^data:(image/[A-Za-z0-9.+-]+);base64,")
                    .find(dataUrl)?.groupValues?.get(1) ?: "image/jpeg"
                val safeName = fileName.replace(Regex("[^A-Za-z0-9._-]"), "_")
                    .ifBlank { "madar-kyc.jpg" }
                val name = if (safeName.contains(".")) safeName else "$safeName.jpg"
                val saved = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    val values = ContentValues().apply {
                        put(MediaStore.Images.Media.DISPLAY_NAME, name)
                        put(MediaStore.Images.Media.MIME_TYPE, mime)
                        put(MediaStore.Images.Media.RELATIVE_PATH,
                            Environment.DIRECTORY_PICTURES + "/Madar")
                        put(MediaStore.Images.Media.IS_PENDING, 1)
                    }
                    val uri = contentResolver.insert(
                        MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                        ?: return false
                    contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
                        ?: return false
                    values.clear()
                    values.put(MediaStore.Images.Media.IS_PENDING, 0)
                    contentResolver.update(uri, values, null, null)
                    true
                } else {
                    val dir = File(getExternalFilesDir(Environment.DIRECTORY_PICTURES), "Madar")
                    dir.mkdirs()
                    val file = File(dir, name)
                    file.writeBytes(bytes)
                    MediaScannerConnection.scanFile(
                        this@MainActivity, arrayOf(file.absolutePath),
                        arrayOf(mime), null)
                    true
                }
                runOnUiThread {
                    Toast.makeText(this@MainActivity,
                        if (saved) "تم تنزيل الصورة" else "تعذر تنزيل الصورة",
                        Toast.LENGTH_SHORT).show()
                }
                saved
            } catch (e: Exception) {
                runOnUiThread {
                    Toast.makeText(this@MainActivity, "تعذر تنزيل الصورة",
                        Toast.LENGTH_SHORT).show()
                }
                false
            }
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        AdminMessagingService.ensureChannel(this)
        requestNotificationPermission()
        fetchPushToken()
        openRequestsOnLoad = wantsRequests(intent)

        webView = WebView(this).apply {
            setBackgroundColor(Color.BLACK)
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT
            )
            settings.apply {
                javaScriptEnabled = true
                domStorageEnabled = true
                databaseEnabled = true
                mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                // Never serve a cached admin page: GitHub Pages sends
                // max-age=600, and a stale cached page kept the old
                // broken buttons alive after the web fix was published.
                cacheMode = WebSettings.LOAD_NO_CACHE
                userAgentString = userAgentString + " MadarAdminApp/" + BuildConfig.VERSION_NAME
                setSupportZoom(false)
                builtInZoomControls = false
                displayZoomControls = false
            }
            // JS dialogs: without a WebChromeClient, confirm()/alert()
            // silently do nothing in a WebView (the approve tap bug).
            webChromeClient = object : WebChromeClient() {
                override fun onJsConfirm(view: WebView, url: String, message: String, result: JsResult): Boolean {
                    android.app.AlertDialog.Builder(this@MainActivity)
                        .setMessage(message)
                        .setPositiveButton("تأكيد") { _, _ -> result.confirm() }
                        .setNegativeButton("إلغاء") { _, _ -> result.cancel() }
                        .setOnCancelListener { result.cancel() }
                        .show()
                    return true
                }
                override fun onJsAlert(view: WebView, url: String, message: String, result: JsResult): Boolean {
                    android.app.AlertDialog.Builder(this@MainActivity)
                        .setMessage(message)
                        .setPositiveButton("حسناً") { _, _ -> result.confirm() }
                        .setOnCancelListener { result.confirm() }
                        .show()
                    return true
                }
            }
            webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                    val url = request.url.toString()
                    if (url.startsWith(ADMIN_URL) || url.contains("supabase.co")) return false
                    return try {
                        startActivity(Intent(Intent.ACTION_VIEW, request.url)); true
                    } catch (e: Exception) { true }
                }
                override fun onPageStarted(view: WebView, url: String, favicon: android.graphics.Bitmap?) {
                    // Every main-frame (re)load — first open, the page's
                    // self-update reload, logout reload — stays covered
                    // until the admin page is painted again. No black gap.
                    if (url.startsWith(ADMIN_URL)) {
                        pagePainted = false
                        loadGeneration++
                        offlineView.visibility = View.GONE
                        loadingView.visibility = View.VISIBLE
                        if (lockView.visibility == View.VISIBLE) lockView.bringToFront()
                        armLoadWatchdog()
                    }
                }
                override fun onPageFinished(view: WebView, url: String) {
                    pageLoaded = true
                    loadTimedOut = false
                    offlineView.visibility = View.GONE
                    injectPushToken()
                    if (openRequestsOnLoad) { openRequestsOnLoad = false; openRequests() }
                    waitAdminPainted(view, 0)
                }
                override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                    // Any main-frame failure shows a message + retry,
                    // never a silent black screen (the 1.0.1 fault:
                    // error view only appeared when fully offline, so
                    // a failed/slow load left pure black after unlock).
                    if (request.isForMainFrame) {
                        loadGeneration++
                        loadingView.visibility = View.GONE
                        offlineView.visibility = View.VISIBLE
                        offlineView.bringToFront()
                        if (lockView.visibility == View.VISIBLE) lockView.bringToFront()
                    }
                }
            }
        }
        webView.clearCache(true)
        webView.addJavascriptInterface(AdminBridge(), "MadarAdminNative")
        lockView = buildLockView()
        offlineView = buildOfflineView()
        loadingView = buildLoadingView()
        val root = FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
            addView(webView)
            addView(loadingView)
            addView(offlineView)
            addView(lockView)
        }
        setContentView(root)

        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                if (lockView.visibility == View.VISIBLE) { confirmExit(); return }
                if (webView.canGoBack()) webView.goBack() else confirmExit()
            }
        })

        loadAdminPage()
        maybeLock()
        checkForUpdate()
    }

    // Fingerprint lock: a saved admin session is covered until the owner
    // unlocks with fingerprint (device PIN/pattern/password fallback).
    // Re-locks when the app returns from the background; a cancelled
    // prompt never re-prompts by itself.
    private fun maybeLock() {
        if (savedToken().isEmpty()) { unlocked = false; lockView.visibility = View.GONE; return }
        if (unlocked) return
        lockView.visibility = View.VISIBLE
        lockView.bringToFront()
        showBiometric()
    }

    private fun showBiometric() {
        if (promptShowing || isFinishing) return
        val manager = BiometricManager.from(this)
        val can = manager.canAuthenticate(
            BiometricManager.Authenticators.BIOMETRIC_WEAK or
                BiometricManager.Authenticators.DEVICE_CREDENTIAL
        )
        if (can != BiometricManager.BIOMETRIC_SUCCESS) return // cover stays; password entry available
        promptShowing = true
        val executor: Executor = ContextCompat.getMainExecutor(this)
        val prompt = BiometricPrompt(this, executor, object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                promptShowing = false
                unlocked = true
                lockView.visibility = View.GONE
            }
            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                promptShowing = false // no auto re-prompt
            }
            override fun onAuthenticationFailed() { /* system shows its own hint */ }
        })
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle("إدارة Madar")
            .setSubtitle("افتح بالبصمة")
            .setAllowedAuthenticators(
                BiometricManager.Authenticators.BIOMETRIC_WEAK or
                    BiometricManager.Authenticators.DEVICE_CREDENTIAL
            )
            .build()
        prompt.authenticate(info)
    }

    private fun buildLockView(): LinearLayout {
        val density = resources.displayMetrics.density
        fun dp(v: Int) = (v * density).toInt()
        val logo = ImageView(this).apply {
            setImageResource(R.mipmap.ic_launcher)
            layoutParams = LinearLayout.LayoutParams(dp(120), dp(120))
        }
        val name = TextView(this).apply {
            text = "إدارة Madar"
            setTextColor(Color.WHITE); textSize = 26f
            typeface = Typeface.DEFAULT_BOLD; gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(16) }
        }
        val unlock = Button(this).apply {
            text = "فتح بالبصمة"
            setTextColor(Color.BLACK); textSize = 16f
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(13).toFloat()
                setColor(Color.rgb(255, 184, 0))
            }
            setPadding(dp(40), dp(13), dp(40), dp(13))
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(34) }
            setOnClickListener { showBiometric() }
        }
        val passwordEntry = Button(this).apply {
            text = "الدخول بكلمة السر"
            setTextColor(Color.rgb(255, 211, 92)); textSize = 15f
            setBackgroundColor(Color.TRANSPARENT)
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(14) }
            setOnClickListener {
                prefs().edit().remove("admin_token").apply()
                unlocked = false
                lockView.visibility = View.GONE
                loadAdminPage()
            }
        }
        return LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setBackgroundColor(Color.BLACK)
            isClickable = true
            visibility = View.GONE
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT
            )
            addView(logo); addView(name); addView(unlock); addView(passwordEntry)
        }
    }

    private fun loadAdminPage() {
        pageLoaded = false
        pagePainted = false
        loadGeneration++
        loadTimedOut = false
        offlineView.visibility = View.GONE
        loadingView.visibility = View.VISIBLE
        if (lockView.visibility == View.VISIBLE) lockView.bringToFront()
        armLoadWatchdog()
        webView.loadUrl(freshAdminUrl())
    }

    // Watchdog: a hung load must not sit on the cover forever; the
    // clear retry screen replaces it. Never silent black.
    private fun armLoadWatchdog() {
        val generation = loadGeneration
        updateHandler.postDelayed({
            if (generation != loadGeneration || pagePainted || isFinishing) return@postDelayed
            loadTimedOut = true
            loadingView.visibility = View.GONE
            offlineView.visibility = View.VISIBLE
            offlineView.bringToFront()
            if (lockView.visibility == View.VISIBLE) lockView.bringToFront()
        }, 20000)
    }

    // The loading cover lifts only when the admin page is actually
    // painted (content present + WebView visual-state confirmation)
    // and the forced-update check from first open has answered
    // (capped, so a slow check never stalls a normal open). An
    // available update therefore shows before the panel, not over it.
    private fun waitAdminPainted(view: WebView, attempt: Int) {
        val generation = loadGeneration
        if (attempt > 200) return // watchdog shows the retry screen
        view.evaluateJavascript(
            "(function(){var h=document.querySelector('header');" +
                "if(!h)return 'no';var r=h.getBoundingClientRect();" +
                "return (r.width>0&&r.height>0)?'yes':'no';})()"
        ) { result ->
            if (generation != loadGeneration) return@evaluateJavascript
            val ready = result != null && result.contains("yes")
            if (ready && updateGateOpen()) {
                var lifted = false
                fun lift() {
                    if (lifted || generation != loadGeneration) return
                    lifted = true
                    pagePainted = true
                    loadingView.visibility = View.GONE
                }
                updateHandler.postDelayed({ lift() }, 3000)
                try {
                    view.postVisualStateCallback(
                        System.currentTimeMillis(),
                        object : WebView.VisualStateCallback() {
                            override fun onComplete(requestId: Long) { lift() }
                        }
                    )
                } catch (e: Exception) { lift() }
            } else {
                updateHandler.postDelayed({ waitAdminPainted(view, attempt + 1) }, 100)
            }
        }
    }

    private fun updateGateOpen(): Boolean {
        if (updateCheckDone) return true
        if (updateCheckStartedAt == 0L) return true
        return System.currentTimeMillis() - updateCheckStartedAt > 2500L
    }

    private fun buildLoadingView(): LinearLayout {
        val density = resources.displayMetrics.density
        fun dp(v: Int) = (v * density).toInt()
        val logo = ImageView(this).apply {
            setImageResource(R.mipmap.ic_launcher)
            layoutParams = LinearLayout.LayoutParams(dp(104), dp(104))
        }
        val name = TextView(this).apply {
            text = "إدارة Madar"
            setTextColor(Color.WHITE); textSize = 24f
            typeface = Typeface.DEFAULT_BOLD; gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(16) }
        }
        val status = TextView(this).apply {
            text = "جارٍ التحميل…"
            setTextColor(Color.rgb(255, 184, 0)); textSize = 15f; gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(14) }
        }
        return LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setBackgroundColor(Color.BLACK)
            isClickable = true
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT
            )
            addView(logo); addView(name); addView(status)
        }
    }

    private fun buildOfflineView(): LinearLayout {
        val density = resources.displayMetrics.density
        fun dp(v: Int) = (v * density).toInt()
        val title = TextView(this).apply {
            text = "تعذر تحميل الإدارة"
            setTextColor(Color.WHITE); textSize = 20f; gravity = Gravity.CENTER
        }
        val retry = Button(this).apply {
            text = "إعادة المحاولة"
            setTextColor(Color.BLACK)
            setBackgroundColor(Color.rgb(255, 184, 0))
            setPadding(dp(36), dp(12), dp(36), dp(12))
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(22) }
            setOnClickListener {
                if (hasConnection()) loadAdminPage()
                else Toast.makeText(this@MainActivity, "لا يوجد اتصال بعد", Toast.LENGTH_SHORT).show()
            }
        }
        return LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setBackgroundColor(Color.BLACK)
            visibility = View.GONE
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT
            )
            addView(title); addView(retry)
        }
    }

    private fun requestNotificationPermission() {
        if (Build.VERSION.SDK_INT < 33) return
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
            == PackageManager.PERMISSION_GRANTED) return
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1001)
    }

    // The admin package has no google-services.json of its own in the
    // madar-invest Firebase project yet, so Firebase is initialised
    // explicitly with the project's public config (same project and
    // sender as the platform app). This registers a real FCM token for
    // the admin app itself, so new-deposit alerts arrive here, not in
    // the customer platform.
    private fun ensureFirebase() {
        if (FirebaseApp.getApps(this).isNotEmpty()) return
        val options = FirebaseOptions.Builder()
            .setApiKey("AIzaSyCbEexWCcgr-V9GDZ9bq7J3Lf2GlGVGZ24")
            .setApplicationId("1:895591761026:android:46202656849fc5231fe09b")
            .setGcmSenderId("895591761026")
            .setProjectId("madar-invest")
            .setStorageBucket("madar-invest.firebasestorage.app")
            .build()
        FirebaseApp.initializeApp(this, options)
    }

    private fun fetchPushToken() {
        try {
            ensureFirebase()
            FirebaseMessaging.getInstance().token.addOnCompleteListener { task ->
                if (task.isSuccessful && !task.result.isNullOrEmpty()) {
                    prefs().edit().putString("push_token", task.result).apply()
                    injectPushToken()
                }
            }
        } catch (e: Exception) { /* push not configured yet */ }
    }

    private fun injectPushToken() {
        if (!::webView.isInitialized) return
        webView.evaluateJavascript("window.__madarAdminPushToken && window.__madarAdminPushToken()", null)
    }

    private fun hasConnection(): Boolean {
        val cm = getSystemService(ConnectivityManager::class.java)
        val network = cm.activeNetwork ?: return false
        val caps = cm.getNetworkCapabilities(network) ?: return false
        return caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
    }

    private fun confirmExit() {
        val now = System.currentTimeMillis()
        if (now - lastBackPress < 2000) finish()
        else {
            lastBackPress = now
            Toast.makeText(this, "اضغط مرة أخرى للخروج", Toast.LENGTH_SHORT).show()
        }
    }

    // Forced update downloads automatically in background; offline opens normally.
    // Runs from first open behind the loading cover; updateGateOpen()
    // holds the panel until this answers (capped), so a forced update
    // shows before the panel instead of appearing over it.
    private fun checkForUpdate() {
        if (updateChecked) return
        updateChecked = true
        updateCheckStartedAt = System.currentTimeMillis()
        Thread {
            var info: JSONObject? = null
            for (url in VERSION_URLS) {
                try {
                    val conn = URL(url + "?t=" + System.currentTimeMillis())
                        .openConnection() as HttpURLConnection
                    conn.connectTimeout = 4000; conn.readTimeout = 4000
                    conn.setRequestProperty("Cache-Control", "no-cache")
                    if (conn.responseCode == 200) {
                        info = JSONObject(conn.inputStream.bufferedReader().readText())
                        break
                    }
                } catch (e: Exception) { /* next source */ }
            }
            updateCheckDone = true
            val json = info ?: return@Thread
            val latest = json.optString("version")
            if (latest.isEmpty() || compareVersions(latest, BuildConfig.VERSION_NAME) <= 0) return@Thread
            val urls = listOf(json.optString("mirrorUrl"), json.optString("githubUrl"))
                .filter { it.isNotEmpty() }.distinct()
            if (urls.isEmpty()) return@Thread
            runOnUiThread { showForcedUpdate(latest, urls) }
        }.start()
    }

    private fun compareVersions(a: String, b: String): Int {
        val pa = a.split("."); val pb = b.split(".")
        for (i in 0 until maxOf(pa.size, pb.size)) {
            val va = pa.getOrNull(i)?.toIntOrNull() ?: 0
            val vb = pb.getOrNull(i)?.toIntOrNull() ?: 0
            if (va != vb) return va - vb
        }
        return 0
    }

    private fun showForcedUpdate(version: String, apkUrls: List<String>) {
        loadingView.visibility = View.GONE
        val density = resources.displayMetrics.density
        fun dp(v: Int) = (v * density).toInt()
        val yellow = Color.rgb(255, 184, 0)
        val progress = ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal).apply {
            max = 100; progress = 0
            progressTintList = ColorStateList.valueOf(yellow)
            visibility = View.GONE
            layoutParams = LinearLayout.LayoutParams(dp(240), ViewGroup.LayoutParams.WRAP_CONTENT)
                .apply { topMargin = dp(26) }
        }
        val status = TextView(this).apply {
            setTextColor(Color.rgb(163, 163, 163)); textSize = 14f; gravity = Gravity.CENTER
            visibility = View.GONE
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(12) }
        }
        val action = Button(this).apply {
            text = "تثبيت الآن"
            visibility = View.GONE
            setTextColor(Color.BLACK); textSize = 17f
            typeface = Typeface.DEFAULT_BOLD
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(14).toFloat()
                setColor(yellow)
            }
            setPadding(dp(48), dp(14), dp(48), dp(14))
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(30) }
        }
        updateProgress = progress; updateStatus = status; updateActionButton = action
        val view = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setBackgroundColor(Color.BLACK)
            isClickable = true
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT
            )
            addView(ImageView(this@MainActivity).apply {
                setImageResource(R.mipmap.ic_launcher)
                layoutParams = LinearLayout.LayoutParams(dp(104), dp(104))
            })
            addView(TextView(this@MainActivity).apply {
                text = "يتوفر تحديث جديد"
                setTextColor(Color.WHITE); textSize = 22f
                typeface = Typeface.DEFAULT_BOLD; gravity = Gravity.CENTER
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT
                ).apply { topMargin = dp(26) }
            })
            addView(TextView(this@MainActivity).apply {
                text = "الإصدار $version"
                setTextColor(yellow); textSize = 15f; gravity = Gravity.CENTER
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT
                ).apply { topMargin = dp(8) }
            })
            addView(progress)
            addView(status)
            addView(action)
        }
        (window.decorView as? ViewGroup)?.let { root ->
            val frame = FrameLayout(this).apply {
                layoutParams = FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT
                )
                addView(view)
            }
            root.addView(frame)
        }
        startOrReattachUpdateDownload(version, apkUrls)
    }

    private fun updatePrefs() = getSharedPreferences("madar_admin_update", Context.MODE_PRIVATE)

    // Forced update downloads automatically via DownloadManager: no
    // download button, continues in background if the user leaves the
    // screen/app, reattaches on return from the persisted id, and on
    // completion shows the install button plus a system notification.
    private fun startOrReattachUpdateDownload(version: String, apkUrls: List<String>) {
        val prefs = updatePrefs()
        if (prefs.getString("version", "") == version) {
            val file = File(File(getExternalFilesDir(null), "updates"), "MadarAdmin-v$version.apk")
            if (prefs.getBoolean("complete", false) && file.exists() && file.length() > 0) {
                onUpdateDownloadComplete(file); return
            }
            val id = prefs.getLong("downloadId", -1L)
            if (id > 0) {
                updateDownloadId = id
                updateDownloading = true
                updateProgress?.visibility = View.VISIBLE
                updateStatus?.visibility = View.VISIBLE
                pollUpdateDownload(version, apkUrls, prefs.getInt("sourceIndex", 0))
                return
            }
        }
        downloadAndInstall(version, apkUrls, 0)
    }

    private fun onUpdateDownloadComplete(file: File) {
        updateDownloading = false
        updatePrefs().edit().putBoolean("complete", true).apply()
        updateProgress?.visibility = View.VISIBLE
        updateProgress?.progress = 100
        updateStatus?.visibility = View.VISIBLE
        updateStatus?.text = "اكتمل التنزيل 100%"
        updateActionButton?.apply {
            text = "تثبيت الآن"
            visibility = View.VISIBLE
            setOnClickListener { installApk(file) }
        }
        installApk(file)
    }

    private fun pollUpdateDownload(version: String, apkUrls: List<String>, sourceIndex: Int) {
        val dm = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
        val id = updateDownloadId
        Thread {
            var done = false
            while (!done) {
                Thread.sleep(500)
                val cursor = try {
                    dm.query(DownloadManager.Query().setFilterById(id))
                } catch (e: Exception) { null }
                if (cursor == null) continue
                cursor.use {
                    if (!it.moveToFirst()) { done = true; return@use }
                    val status = it.getInt(it.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS))
                    val downloaded = it.getLong(it.getColumnIndexOrThrow(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR))
                    val total = it.getLong(it.getColumnIndexOrThrow(DownloadManager.COLUMN_TOTAL_SIZE_BYTES))
                    when (status) {
                        DownloadManager.STATUS_SUCCESSFUL -> {
                            done = true
                            val file = File(
                                File(getExternalFilesDir(null), "updates"), "MadarAdmin-v$version.apk"
                            )
                            runOnUiThread {
                                if (file.exists() && file.length() > 0) onUpdateDownloadComplete(file)
                                else { updateDownloading = false; downloadAndInstall(version, apkUrls, sourceIndex) }
                            }
                        }
                        DownloadManager.STATUS_FAILED -> {
                            done = true
                            runOnUiThread {
                                updateDownloading = false
                                val next = if (sourceIndex < apkUrls.lastIndex) sourceIndex + 1 else 0
                                updateStatus?.text = "تعذر التنزيل، إعادة المحاولة تلقائيًا…"
                                updateHandler.postDelayed(
                                    { downloadAndInstall(version, apkUrls, next) }, 5000
                                )
                            }
                        }
                        else -> {
                            val pct = if (total > 0)
                                ((downloaded * 100) / total).toInt().coerceIn(0, 100) else 0
                            runOnUiThread {
                                updateProgress?.progress = pct
                                updateStatus?.text = "جارٍ التنزيل $pct%"
                            }
                        }
                    }
                }
            }
        }.start()
    }

    // Visible download progress: bar + percentage on the update screen
    // itself (the old code only toasted "started" and polled silently,
    // so the screen looked frozen). Failure shows a clear message with
    // a retry button and falls back mirror -> GitHub.
    private fun downloadAndInstall(version: String, apkUrls: List<String>, sourceIndex: Int) {
        if (updateDownloading) return
        val apkUrl = apkUrls.getOrNull(sourceIndex) ?: return
        try {
            val fileName = "MadarAdmin-v$version.apk"
            // Download into the app's own external files dir: it is the
            // path file_paths.xml exposes through FileProvider. The old
            // public Downloads destination was outside those paths, so
            // getUriForFile threw and tapping install only toasted.
            val dir = File(getExternalFilesDir(null), "updates").apply { mkdirs() }
            File(dir, fileName).delete()
            val request = DownloadManager.Request(Uri.parse(apkUrl)).apply {
                setTitle("إدارة Madar $version")
                setDescription("جارٍ تنزيل التحديث")
                setMimeType("application/vnd.android.package-archive")
                setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
                setDestinationInExternalFilesDir(this@MainActivity, null, "updates/$fileName")
            }
            val dm = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
            val id = dm.enqueue(request)
            updateDownloadId = id
            updatePrefs().edit().putString("version", version)
                .putLong("downloadId", id)
                .putInt("sourceIndex", sourceIndex)
                .putBoolean("complete", false).apply()
            updateDownloading = true
            updateActionButton?.visibility = View.GONE
            updateProgress?.visibility = View.VISIBLE
            updateProgress?.progress = 0
            updateStatus?.visibility = View.VISIBLE
            updateStatus?.text = "جارٍ التنزيل 0%"
            pollUpdateDownload(version, apkUrls, sourceIndex)
        } catch (e: Exception) {
            updateDownloading = false
            updateStatus?.visibility = View.VISIBLE
            updateStatus?.text = "تعذر التنزيل، إعادة المحاولة تلقائيًا…"
            val next = if (sourceIndex < apkUrls.lastIndex) sourceIndex + 1 else 0
            updateHandler.postDelayed({ downloadAndInstall(version, apkUrls, next) }, 5000)
        }
    }

    private fun installApk(file: File) {
        // Without the unknown-sources permission Android will not open
        // the installer from here; send the user to the exact settings
        // screen for this app instead of failing silently.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !packageManager.canRequestPackageInstalls()
        ) {
            Toast.makeText(
                this,
                "فعّل «السماح بتثبيت التطبيقات» لإدارة Madar ثم ارجع واكبس تثبيت الآن",
                Toast.LENGTH_LONG
            ).show()
            try {
                startActivity(
                    Intent(
                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.parse("package:$packageName")
                    ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                )
            } catch (e: Exception) { /* settings screen unavailable */ }
            return
        }
        try {
            val uri = FileProvider.getUriForFile(this, packageName + ".fileprovider", file)
            startActivity(Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            })
        } catch (e: Exception) {
            updateStatus?.text = "تعذر فتح المثبّت، اكبس تثبيت الآن مرة أخرى"
            Toast.makeText(this, "تعذر فتح المثبّت، حاول مرة أخرى", Toast.LENGTH_LONG).show()
        }
    }

    override fun onStop() {
        super.onStop()
        if (!isChangingConfigurations) wentToBackground = true
    }

    override fun onResume() {
        super.onResume()
        if (wentToBackground) {
            wentToBackground = false
            unlocked = false
            maybeLock()
        }
        if (pageLoaded) injectPushToken()
    }

    override fun onDestroy() {
        if (::webView.isInitialized) webView.destroy()
        super.onDestroy()
    }

    companion object {
        private const val ADMIN_URL = "https://compsaan.github.io/MadarSupabase/admin.html"
        private val VERSION_URLS = listOf(
            "https://compsaan.github.io/MadarInvest/app-version-admin.json",
            "https://cdn.jsdelivr.net/gh/compsaan/MadarInvest@main/app-version-admin.json",
            "https://raw.githubusercontent.com/compsaan/MadarInvest/main/app-version-admin.json"
        )
    }
}
