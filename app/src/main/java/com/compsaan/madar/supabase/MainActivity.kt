package com.compsaan.madar.supabase

import android.annotation.SuppressLint
import android.app.DownloadManager
import android.content.Context
import android.content.Intent
import android.content.BroadcastReceiver
import android.content.IntentFilter
import android.graphics.Color
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Bundle
import android.os.Environment
import android.graphics.Rect
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.InputMethodManager
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.URLUtil
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.animation.ObjectAnimator
import android.animation.PropertyValuesHolder
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.view.animation.AccelerateDecelerateInterpolator
import android.widget.Button
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.ProgressBar
import android.widget.Toast
import android.content.res.ColorStateList
import androidx.core.content.FileProvider
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.zip.GZIPInputStream
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.result.contract.ActivityResultContracts
import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.provider.MediaStore
import android.provider.Settings
import androidx.core.content.ContextCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.google.firebase.FirebaseApp
import com.google.firebase.messaging.FirebaseMessaging
import androidx.credentials.CredentialManager
import androidx.credentials.GetCredentialRequest
import androidx.credentials.exceptions.GetCredentialCancellationException
import androidx.credentials.exceptions.GetCredentialException
import androidx.lifecycle.lifecycleScope
import com.google.android.libraries.identity.googleid.GetSignInWithGoogleOption
import com.google.android.libraries.identity.googleid.GoogleIdTokenCredential
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : ComponentActivity() {

    private lateinit var webView: WebView
    private lateinit var offlineView: LinearLayout
    private lateinit var splashView: LinearLayout
    private lateinit var updateView: LinearLayout
    private lateinit var updateVersionText: TextView
    private lateinit var updateStatusText: TextView
    private lateinit var updateProgress: ProgressBar
    private lateinit var updateButton: FrameLayout
    private lateinit var updateButtonText: TextView
    private lateinit var updateLoadingLines: LinearLayout
    private lateinit var updateDownloadingRow: LinearLayout
    private var updateDownloadId = -1L
    private var updateSourceIndex = 0
    private var installPromptShown = false
    private val updateHandler = Handler(Looper.getMainLooper())
    private val updatePoll = object : Runnable { override fun run() { pollUpdateDownload(); if (updateDownloading) updateHandler.postDelayed(this, 500) } }
    private val updateReceiver = object : BroadcastReceiver() { override fun onReceive(c: Context?, i: Intent?) { if (i?.getLongExtra(DownloadManager.EXTRA_DOWNLOAD_ID, -1L) == updateDownloadId) pollUpdateDownload() } }
    private val updateLoadingAnimators = mutableListOf<ObjectAnimator>()
    private var updateChecked = false
    @Volatile private var updateCheckDone = false
    @Volatile private var updateCheckStartedAt = 0L
    private var updateDownloading = false
    private var latestVersion = ""
    private var mirrorApkUrl = ""
    private var githubApkUrl = ""
    private var downloadedApk: File? = null
    private var splashHidden = false
    private var splashHideRequested = false
    private var splashShownAt = 0L
    private var splashGeneration = 0
    private var splashWatchdogRetries = 0
    private var visualStateRequestId = 0L
    private val splashHandler = Handler(Looper.getMainLooper())
    @Volatile private var pendingApplyRetryScheduled = false
    @Volatile private var suppressNextSplashCover = false
    // While the app stays open, re-check the direct source every
    // minute so a platform published mid-session is picked up
    // without waiting for a reopen; also retries applying a
    // downloaded platform that was deferred for a safe screen.
    private var platformRecheckTick = 0
    private val platformRecheck = object : Runnable {
        override fun run() {
            if (pageLoaded) {
                // Applying a downloaded platform is retried every
                // 15s so returning to a safe screen picks the edit
                // up promptly; the network re-check stays minutely.
                applyPendingPlatformIfSafe()
                if (++platformRecheckTick % 4 == 0) {
                    checkPlatformUpdateInBackground(force = true)
                }
            }
            splashHandler.postDelayed(this, 15000L)
        }
    }
    private var pageLoaded = false
    private var triedMirror = false
    @Volatile private var currentPlatformHash = ""
    @Volatile private var currentPlatformVersion = ""
    @Volatile private var displayedPlatformVersion = ""
    @Volatile private var localPlatformHtml: String? = null
    private var lastBackPress = 0L
    private var fileCallback: ValueCallback<Array<Uri>>? = null
    private var pendingCameraUri: Uri? = null
    private var pendingCameraFile: File? = null
    private var openBellOnLoad = false
    private var pendingDeepLink: Array<String>? = null
    private var pendingReferralCode: String? = null
    private val googleSignInInFlight = AtomicBoolean(false)
    // Keyboard/back coordination: native IME insets + visible-frame
    // heuristic + JS focused-editable report. First back with the
    // keyboard open closes ONLY the keyboard; second back navigates.
    @Volatile private var imeVisibleByInsets = false
    @Volatile private var imeVisibleByFrame = false
    @Volatile private var editableFocused = false
    @Volatile private var jsKeyboardLikely = false
    @Volatile private var suppressImeVisibleUntil = 0L

    private val filePicker = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { result ->
        val cameraUri = pendingCameraUri
        val cameraFile = pendingCameraFile
        pendingCameraUri = null
        pendingCameraFile = null
        val uris = if (cameraUri != null) {
            // Camera capture writes to the FileProvider URI we supplied;
            // the result intent itself normally carries no data URI.
            if (result.resultCode == RESULT_OK && cameraFile != null &&
                cameraFile.exists() && cameraFile.length() > 0L
            ) arrayOf(cameraUri) else {
                cameraFile?.delete()
                null
            }
        } else {
            WebChromeClient.FileChooserParams.parseResult(result.resultCode, result.data)
        }
        fileCallback?.onReceiveValue(uris)
        fileCallback = null
    }

    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            runOnUiThread {
                if (updateView.visibility != View.VISIBLE) offlineView.visibility = View.GONE
                if (!pageLoaded && updateView.visibility != View.VISIBLE) loadPlatform()
                checkForUpdate()
            }
        }
        override fun onLost(network: Network) {
            // A loaded platform stays open from cache; the offline
            // screen is only for an actual disconnect before any
            // platform could open.
            runOnUiThread {
                if (!pageLoaded && !hasConnection()) {
                    hideSplash(); offlineView.visibility = View.VISIBLE
                }
            }
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Madar notifications: channel in Madar identity, native permission
        // dialog on first open (before login), token fetched when Firebase
        // config is present. All guarded so the app runs before setup ends.
        MadarMessagingService.ensureChannel(this)
        requestNotificationPermission()
        pendingDeepLink = deepLinkFrom(intent)
        pendingReferralCode = referralCodeFrom(intent)
        openBellOnLoad = pendingDeepLink == null && intent?.getBooleanExtra(MadarMessagingService.EXTRA_OPEN_BELL, false) == true
        fetchPushToken()

        webView = WebView(this).apply {
            setBackgroundColor(Color.BLACK)
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT
            )
            settings.apply {
                javaScriptEnabled = true
                domStorageEnabled = true
                databaseEnabled = true
                mediaPlaybackRequiresUserGesture = false
                mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                // Cache restored for instant open; session token lives in
                // native storage, so cached code can no longer lose the
                // account. Background check below refreshes stale platform.
                cacheMode = WebSettings.LOAD_DEFAULT
                userAgentString = userAgentString + " MadarApp/" + BuildConfig.VERSION_NAME
                setSupportZoom(false)
                builtInZoomControls = false
                displayZoomControls = false
            }
            webViewClient = object : WebViewClient() {
                // Serve the platform document from the embedded /
                // stored local copy: the request for the platform
                // URL never touches the network, so first open is
                // instant even if GitHub hangs. Origin stays the
                // real platform origin (storage/session unchanged).
                override fun shouldInterceptRequest(
                    view: WebView, request: WebResourceRequest
                ): WebResourceResponse? {
                    val url = request.url.toString()
                    val isPlatformDoc = url == PRIMARY_URL ||
                        url == PRIMARY_URL + "index.html" ||
                        url.startsWith(PRIMARY_URL + "?") ||
                        url.startsWith(PRIMARY_URL + "index.html?")
                    if (isPlatformDoc) {
                        val html = localPlatformHtml ?: bestLocalPlatform()
                        if (html != null) {
                            localPlatformHtml = html
                            return WebResourceResponse(
                                "text/html", "UTF-8",
                                java.io.ByteArrayInputStream(
                                    html.toByteArray(Charsets.UTF_8))
                            )
                        }
                    }
                    return null
                }

                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                    val url = request.url.toString()
                    // Radical anti-hang rule: the platform always runs
                    // from the copy embedded in the APK / stored on
                    // device. A page self-update reload (pv=) or any
                    // navigation to the remote platform file must
                    // never replace it with a network load that can
                    // hang on the splash; fetch the new copy in the
                    // background instead and apply it safely.
                    if (request.isForMainFrame &&
                        (url.startsWith(PRIMARY_URL) || url.startsWith(MIRROR_PREFIX))
                    ) {
                        checkPlatformUpdateInBackground(force = true)
                        return true
                    }
                    if (url.contains("supabase.co") || url.contains("googleapis.com")
                    ) return false
                    // Authenticator download links must open the official
                    // Google Play Store, never the phone maker's store
                    // (market:// would resolve to the device default).
                    // Pin the intent to com.android.vending; if Play
                    // cannot open, fall back to Chrome specifically.
                    val playId = when {
                        request.url.host == "play.google.com" ->
                            request.url.getQueryParameter("id")
                        request.url.scheme == "market" ->
                            request.url.getQueryParameter("id")
                        else -> null
                    }
                    if (!playId.isNullOrBlank()) {
                        val playUrl = Uri.parse(
                            "https://play.google.com/store/apps/details?id=" +
                                Uri.encode(playId))
                        try {
                            startActivity(Intent(Intent.ACTION_VIEW, playUrl).apply {
                                setPackage("com.android.vending")
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            })
                        } catch (e: Exception) {
                            try {
                                startActivity(Intent(Intent.ACTION_VIEW, playUrl).apply {
                                    setPackage("com.android.chrome")
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                })
                            } catch (e2: Exception) {
                                try {
                                    startActivity(Intent(Intent.ACTION_VIEW, playUrl)
                                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                                } catch (e3: Exception) { /* no browser */ }
                            }
                        }
                        return true
                    }
                    return try {
                        startActivity(Intent(Intent.ACTION_VIEW, request.url)); true
                    } catch (e: Exception) { true }
                }

                override fun onPageStarted(view: WebView, url: String, favicon: android.graphics.Bitmap?) {
                    // Any main-frame (re)load — first open, the background
                    // reload after a new platform publish, mirror fallback —
                    // is covered by the splash until the platform is painted
                    // again. Never a silent black gap, never loading lines.
                    if (url.startsWith(PRIMARY_URL) || url.startsWith(MIRROR_PREFIX)) {
                        pageLoaded = true
                        // Silent background apply during use: no
                        // splash cover over the running platform.
                        if (suppressNextSplashCover) {
                            suppressNextSplashCover = false
                        } else {
                            showSplashCover()
                        }
                    }
                }

                override fun onPageFinished(view: WebView, url: String) {
                    pageLoaded = true
                    offlineView.visibility = View.GONE
                    // Only now start the platform-content check: it
                    // downloads the whole file, and running it beside
                    // the first load starved weak connections and
                    // pushed the open past the splash watchdog.
                    // The lightweight version check already started
                    // at loadPlatform(); this is only a safety net.
                    checkPlatformUpdateInBackground()
                    view.evaluateJavascript(BACK_BRIDGE_JS, null)
                    injectPushToken()
                    pendingDeepLink?.let { pendingDeepLink = null; openDeepLink(it) }
                    pendingReferralCode?.let { pendingReferralCode = null; applyReferralCode(it) }
                    if (openBellOnLoad) { openBellOnLoad = false; openBell() }
                    waitForPlatformReady(view, 0)
                }

                override fun onReceivedError(
                    view: WebView, request: WebResourceRequest, error: WebResourceError
                ) {
                    if (!request.isForMainFrame) return
                    // Embedded copy is the fallback for everything:
                    // no mirror network load, no offline screen.
                    if (!triedMirror) {
                        triedMirror = true
                        loadEmbeddedPlatform()
                    } else {
                        hideSplash()
                    }
                }
            }
            webChromeClient = object : WebChromeClient() {
                override fun onShowFileChooser(
                    view: WebView,
                    callback: ValueCallback<Array<Uri>>,
                    params: FileChooserParams
                ): Boolean {
                    fileCallback?.onReceiveValue(null)
                    fileCallback = callback
                    pendingCameraUri = null
                    pendingCameraFile = null
                    return try {
                        if (params.isCaptureEnabled()) {
                            // params.createIntent() ignores the web
                            // capture attribute on Android and opens the
                            // gallery/file picker. Launch the real camera
                            // and let it write the original photo to our
                            // private cache through FileProvider.
                            val dir = File(cacheDir, "kyc-camera").apply { mkdirs() }
                            val photo = File(dir, "kyc-" + System.currentTimeMillis() + ".jpg")
                            val uri = FileProvider.getUriForFile(
                                this@MainActivity,
                                packageName + ".fileprovider",
                                photo
                            )
                            val intent = Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                                putExtra(MediaStore.EXTRA_OUTPUT, uri)
                                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                clipData = android.content.ClipData.newUri(
                                    contentResolver, "Madar KYC photo", uri
                                )
                            }
                            if (intent.resolveActivity(packageManager) == null) {
                                throw IllegalStateException("No camera app available")
                            }
                            pendingCameraUri = uri
                            pendingCameraFile = photo
                            filePicker.launch(intent)
                        } else {
                            filePicker.launch(params.createIntent())
                        }
                        true
                    } catch (e: Exception) {
                        pendingCameraFile?.delete()
                        pendingCameraUri = null
                        pendingCameraFile = null
                        fileCallback = null; false
                    }
                }
            }
            setDownloadListener { url, userAgent, contentDisposition, mimeType, _ ->
                try {
                    val request = DownloadManager.Request(Uri.parse(url)).apply {
                        setMimeType(mimeType)
                        addRequestHeader("User-Agent", userAgent)
                        addRequestHeader("Cookie", CookieManager.getInstance().getCookie(url) ?: "")
                        setTitle(URLUtil.guessFileName(url, contentDisposition, mimeType))
                        setNotificationVisibility(
                            DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED
                        )
                        setDestinationInExternalPublicDir(
                            Environment.DIRECTORY_DOWNLOADS,
                            URLUtil.guessFileName(url, contentDisposition, mimeType)
                        )
                    }
                    (getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager).enqueue(request)
                    Toast.makeText(this@MainActivity, "بدأ التحميل", Toast.LENGTH_SHORT).show()
                } catch (e: Exception) {
                    Toast.makeText(this@MainActivity, "تعذر بدء التحميل", Toast.LENGTH_SHORT).show()
                }
            }
        }
        CookieManager.getInstance().setAcceptThirdPartyCookies(webView, true)
        webView.addJavascriptInterface(SessionBridge(this), "MadarNative")

        offlineView = buildOfflineView()
        splashView = buildSplashView()
        splashShownAt = System.currentTimeMillis()
        updateView = buildUpdateView()
        try {
            val filter = IntentFilter(DownloadManager.ACTION_DOWNLOAD_COMPLETE)
            if (Build.VERSION.SDK_INT >= 33) registerReceiver(updateReceiver, filter, Context.RECEIVER_EXPORTED)
            else registerReceiver(updateReceiver, filter)
        } catch (e: Exception) { }

        val root = FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
            addView(webView)
            addView(offlineView)
            addView(splashView)
            addView(updateView)
        }
        setContentView(root)
        armSplashWatchdog()
        installKeyboardTracking(root)

        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() = handleBack()
        })

        val cm = getSystemService(ConnectivityManager::class.java)
        cm.registerDefaultNetworkCallback(networkCallback)

        if (savedInstanceState != null) {
            webView.restoreState(savedInstanceState)
            pageLoaded = true
            // Splash stays until the restored platform is painted again.
            waitForPlatformReady(webView, 0)
        } else {
            // Even with no connection, try the cached platform first;
            // the offline screen appears only if nothing cached can
            // open (main-frame error / watchdog with no connection).
            loadPlatform()
        }
        if (hasConnection()) checkForUpdate()
        splashHandler.postDelayed(platformRecheck, 15000L)
    }


    // Approved splash model: sharp black, logo, "Madar", three yellow dots. No glow.
    private fun buildSplashView(): LinearLayout {
        val density = resources.displayMetrics.density
        fun dp(v: Int) = (v * density).toInt()
        val logo = ImageView(this).apply {
            setImageResource(R.mipmap.ic_launcher)
            layoutParams = LinearLayout.LayoutParams(dp(132), dp(132))
        }
        val name = TextView(this).apply {
            text = "Madar"
            setTextColor(Color.WHITE)
            textSize = 34f
            typeface = Typeface.DEFAULT_BOLD
            letterSpacing = 0.015f
            gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(18) }
        }
        val dots = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            layoutDirection = View.LAYOUT_DIRECTION_LTR
            clipChildren = false
            clipToPadding = false
            setPadding(dp(4), dp(8), dp(4), dp(8))
            elevation = dp(4).toFloat()
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(16) }
        }
        for (i in 0 until 3) {
            val dot = View(this).apply {
                background = GradientDrawable().apply {
                    shape = GradientDrawable.OVAL
                    setColor(Color.rgb(255, 184, 0))
                }
                layoutParams = LinearLayout.LayoutParams(dp(9), dp(9)).apply {
                    if (i > 0) marginStart = dp(9)
                }
            }
            dots.addView(dot)
            ObjectAnimator.ofPropertyValuesHolder(
                dot,
                PropertyValuesHolder.ofFloat(View.ALPHA, 0.25f, 1f, 0.25f),
                PropertyValuesHolder.ofFloat(View.TRANSLATION_Y, 0f, -dp(5).toFloat(), 0f)
            ).apply {
                duration = 1100
                startDelay = i * 180L
                repeatCount = ObjectAnimator.INFINITE
                interpolator = AccelerateDecelerateInterpolator()
                start()
            }
        }
        return LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setBackgroundColor(Color.BLACK)
            clipChildren = false
            clipToPadding = false
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT
            )
            addView(logo); addView(name); addView(dots)
        }
    }

    // Splash keeps its original basic duration: logo, Madar and the three
    // dots complete their cycle leisurely, the SAME minimum whether the
    // user is signed in or signed out. Faster opening must not cut it.
    private fun hideSplash() {
        if (splashHidden || splashHideRequested) return
        splashHideRequested = true
        val generation = splashGeneration
        val elapsed = System.currentTimeMillis() - splashShownAt
        val remaining = (1600L - elapsed).coerceAtLeast(0L)
        splashHandler.postDelayed({
            if (generation != splashGeneration) return@postDelayed
            splashHidden = true
            if (::splashView.isInitialized) {
                splashView.animate().alpha(0f).setDuration(300).withEndAction {
                    if (generation == splashGeneration) splashView.visibility = View.GONE
                }.start()
            }
        }, remaining)
    }

    // Re-cover the WebView with the same splash (same look) while a
    // main-frame reload runs, e.g. the background reload after a new
    // platform publish. The basic minimum duration was already served
    // at first open, so the cover lifts as soon as the platform is
    // painted again — no silent black, no loading lines in between.
    private fun showSplashCover() {
        if (!::splashView.isInitialized) return
        if (::updateView.isInitialized && updateView.visibility == View.VISIBLE) return
        if (!splashHidden && !splashHideRequested && splashView.visibility == View.VISIBLE) return
        splashGeneration++
        splashHidden = false
        splashHideRequested = false
        splashShownAt = System.currentTimeMillis() - 1600L
        splashView.animate().cancel()
        splashView.alpha = 1f
        splashView.visibility = View.VISIBLE
        splashView.bringToFront()
        if (::offlineView.isInitialized) offlineView.visibility = View.GONE
        armSplashWatchdog()
    }

    // A hung load must not sit on the splash forever either: after a
    // generous ceiling the clear retry screen replaces it.
    private fun armSplashWatchdog() {
        val generation = splashGeneration
        splashHandler.postDelayed({
            if (generation != splashGeneration || splashHidden || splashHideRequested) return@postDelayed
            if (::updateView.isInitialized && updateView.visibility == View.VISIBLE) return@postDelayed
            // The embedded platform needs no network, so a long
            // splash is never justified: lift it onto the platform.
            splashHidden = true
            splashView.visibility = View.GONE
        }, 25000)
    }

    // Keep the one native splash until the platform is actually painted:
    // boot finished (__madarReady), the web boot-lines and web splash are
    // gone, an active screen has real size, the forced-update check has
    // answered (bounded, so a slow check never stalls a normal open),
    // and the WebView confirms the frame was drawn (visual state). Only
    // then does the splash lift, straight onto the platform.
    private fun waitForPlatformReady(view: WebView, attempt: Int) {
        if (splashHidden || splashHideRequested) return
        val generation = splashGeneration
        if (attempt > 60) {
            // 6s absolute ceiling: embedded platform is local, so
            // lift the splash onto it rather than ever hanging.
            splashHidden = true
            splashView.visibility = View.GONE
            return
        }
        view.evaluateJavascript(PLATFORM_PAINTED_JS) { result ->
            if (generation != splashGeneration || splashHidden || splashHideRequested) return@evaluateJavascript
            val paintedReady = result != null && result.contains("yes")
            if (paintedReady && updateGateOpen()) {
                val requestId = ++visualStateRequestId
                var lifted = false
                fun lift() {
                    if (lifted || generation != splashGeneration) return
                    lifted = true
                    hideSplash()
                }
                // Fallback only if the visual-state callback never fires
                // (e.g. app backgrounded mid-boot); the frame is ready.
                splashHandler.postDelayed({ lift() }, 700)
                try {
                    view.postVisualStateCallback(requestId, object : WebView.VisualStateCallback() {
                        override fun onComplete(requestId: Long) { lift() }
                    })
                } catch (e: Exception) { lift() }
            } else {
                splashHandler.postDelayed({ waitForPlatformReady(view, attempt + 1) }, 100)
            }
        }
    }

    // The forced-update check runs from first open, behind the splash.
    // The platform opens only after it answers, so an available update
    // shows its screen before home — but the wait is capped, so a slow
    // or failed check never slows a normal open (a late-found update
    // still takes over, as before).
    private fun updateGateOpen(): Boolean {
        if (updateCheckDone) return true
        if (updateCheckStartedAt == 0L) return true
        return System.currentTimeMillis() - updateCheckStartedAt > 2500L
    }

    // The platform-content check never gates the open: the app
    // opens normally from the local copy, and a newer platform is
    // downloaded and applied in the background during use.

    private fun buildOfflineView(): LinearLayout {
        val density = resources.displayMetrics.density
        fun dp(v: Int) = (v * density).toInt()
        val title = TextView(this).apply {
            text = "لا يوجد اتصال بالإنترنت"
            setTextColor(Color.WHITE); textSize = 20f; gravity = Gravity.CENTER
        }
        val body = TextView(this).apply {
            text = "تحقق من اتصالك ثم حاول مرة أخرى."
            setTextColor(Color.rgb(163, 163, 163)); textSize = 15f; gravity = Gravity.CENTER
            setPadding(0, dp(10), 0, dp(24))
        }
        val retry = Button(this).apply {
            text = "إعادة المحاولة"
            setTextColor(Color.BLACK)
            setBackgroundColor(Color.rgb(255, 184, 0))
            setPadding(dp(36), dp(12), dp(36), dp(12))
            setOnClickListener {
                if (hasConnection()) {
                    offlineView.visibility = View.GONE
                    triedMirror = false
                    showSplashCover()
                    loadPlatform()
                } else {
                    Toast.makeText(this@MainActivity, "لا يوجد اتصال بعد", Toast.LENGTH_SHORT).show()
                }
            }
        }
        return LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setBackgroundColor(Color.BLACK)
            setPadding(dp(32), dp(32), dp(32), dp(32))
            visibility = View.GONE
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT
            )
            addView(title); addView(body); addView(retry)
        }
    }


    // Forced update screen: Madar identity, compact, only "update now".
    // No close, no remind-later, back does not bypass.
    private fun buildUpdateView(): LinearLayout {
        val density = resources.displayMetrics.density
        fun dp(v: Int) = (v * density).toInt()
        val yellow = Color.rgb(255, 184, 0)
        val logo = ImageView(this).apply {
            setImageResource(R.mipmap.ic_launcher)
            layoutParams = LinearLayout.LayoutParams(dp(104), dp(104))
        }
        val name = TextView(this).apply {
            text = "Madar"
            setTextColor(Color.WHITE); textSize = 28f
            typeface = Typeface.DEFAULT_BOLD; gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(14) }
        }
        val title = TextView(this).apply {
            text = "يتوفر تحديث جديد"
            setTextColor(Color.WHITE); textSize = 22f
            typeface = Typeface.DEFAULT_BOLD; gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(30) }
        }
        updateVersionText = TextView(this).apply {
            setTextColor(yellow); textSize = 15f; gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(8) }
        }
        val body = TextView(this).apply {
            text = "حدّث التطبيق للمتابعة"
            setTextColor(Color.rgb(163, 163, 163)); textSize = 15f; gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(8) }
        }
        updateProgress = ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal).apply {
            max = 100; progress = 0
            progressTintList = ColorStateList.valueOf(yellow)
            visibility = View.GONE
            layoutParams = LinearLayout.LayoutParams(dp(240), ViewGroup.LayoutParams.WRAP_CONTENT)
                .apply { topMargin = dp(26) }
        }
        updateStatusText = TextView(this).apply {
            setTextColor(Color.rgb(163, 163, 163)); textSize = 14f; gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(12) }
        }
        updateButtonText = TextView(this).apply {
            text = "تحديث الآن"
            setTextColor(Color.BLACK); textSize = 17f
            typeface = Typeface.DEFAULT_BOLD; gravity = Gravity.CENTER
        }
        // Approved Madar loading indicator: three close thin vertical
        // lines (2dp wide, 4dp gap, 18dp tall) lengthening/shortening
        // in alternation — same style as the web .madar-loading-lines.
        updateLoadingLines = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            layoutDirection = View.LAYOUT_DIRECTION_LTR
            visibility = View.GONE
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, dp(20)
            )
            repeat(3) { index ->
                val line = View(this@MainActivity).apply {
                    background = GradientDrawable().apply {
                        shape = GradientDrawable.RECTANGLE
                        cornerRadius = dp(2).toFloat()
                        setColor(yellow)
                    }
                    layoutParams = LinearLayout.LayoutParams(dp(2), dp(18)).apply {
                        if (index > 0) marginStart = dp(4)
                    }
                }
                addView(line)
                updateLoadingAnimators.add(
                    ObjectAnimator.ofFloat(line, View.SCALE_Y, 0.35f, 1f).apply {
                        duration = 360
                        startDelay = index * 120L
                        repeatCount = ObjectAnimator.INFINITE
                        repeatMode = ObjectAnimator.REVERSE
                        interpolator = AccelerateDecelerateInterpolator()
                    }
                )
            }
        }
        updateDownloadingRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            layoutDirection = View.LAYOUT_DIRECTION_RTL
            visibility = View.GONE
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(22) }
            addView(updateLoadingLines)
        }
        updateButtonText.text = "تثبيت الآن"
        updateButton = FrameLayout(this).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(14).toFloat()
                setColor(yellow)
            }
            isClickable = true; isFocusable = true
            visibility = View.GONE
            layoutParams = LinearLayout.LayoutParams(dp(240), dp(54))
                .apply { topMargin = dp(26) }
            addView(updateButtonText.apply {
                layoutParams = FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT
                )
            })
            setOnClickListener { downloadedApk?.let { installApk(it) } }
        }
        return LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setBackgroundColor(Color.BLACK)
            setPadding(dp(32), dp(32), dp(32), dp(32))
            visibility = View.GONE
            isClickable = true
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT
            )
            addView(logo); addView(name); addView(title); addView(updateVersionText)
            addView(body); addView(updateProgress); addView(updateStatusText); addView(updateDownloadingRow); addView(updateButton)
        }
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

    // If the check fails or the device is offline, the app opens normally.
    // Runs from first open behind the splash; updateGateOpen() holds the
    // platform until this answers (capped), so a forced update shows
    // before home instead of appearing over it.
    private fun checkForUpdate() {
        if (updateChecked || !::updateView.isInitialized) return
        updateChecked = true
        updateCheckStartedAt = System.currentTimeMillis()
        Thread {
            // Direct sources first, newest answer wins: Pages can
            // lag a minute behind a publish while raw GitHub is
            // already fresh, and first-answer-wins hid the update.
            // The mirror is backup only, when no direct source
            // answers at all.
            fun fetchGroup(urls: List<String>, deadlineMs: Long): JSONObject? {
                val results =
                    java.util.concurrent.LinkedBlockingQueue<JSONObject>()
                val threads = urls.map { url ->
                    Thread {
                        try {
                            val conn = URL(
                                url + "?t=" + System.currentTimeMillis()
                            ).openConnection() as HttpURLConnection
                            conn.connectTimeout = 3500
                            conn.readTimeout = 3500
                            conn.setRequestProperty(
                                "Cache-Control", "no-cache")
                            if (conn.responseCode == 200) {
                                results.offer(JSONObject(
                                    conn.inputStream.bufferedReader()
                                        .readText()))
                            }
                        } catch (e: Exception) { /* other source */ }
                    }.apply { isDaemon = true; start() }
                }
                var best: JSONObject? = null
                val deadline = System.currentTimeMillis() + deadlineMs
                var graceDeadline = Long.MAX_VALUE
                while (System.currentTimeMillis() < deadline &&
                    System.currentTimeMillis() < graceDeadline) {
                    val j = results.poll(
                        200, java.util.concurrent.TimeUnit.MILLISECONDS)
                    if (j != null) {
                        val v = j.optString("version")
                        if (v.isNotEmpty() && (best == null ||
                                compareVersions(
                                    v, best!!.optString("version")) > 0)
                        ) best = j
                        if (best != null && compareVersions(
                                best!!.optString("version"),
                                BuildConfig.VERSION_NAME) > 0 &&
                            graceDeadline == Long.MAX_VALUE) {
                            graceDeadline =
                                System.currentTimeMillis() + 500L
                        }
                    }
                    if (threads.none { it.isAlive } &&
                        results.isEmpty()) break
                }
                return best
            }
            var info = fetchGroup(DIRECT_VERSION_URLS, 3000L)
            if (info == null) {
                info = fetchGroup(listOf(MIRROR_VERSION_URL), 4000L)
            }
            updateCheckDone = true
            val json = info ?: return@Thread
            val latest = json.optString("version")
            if (latest.isEmpty()) return@Thread
            if (compareVersions(latest, BuildConfig.VERSION_NAME) > 0) {
                latestVersion = latest
                mirrorApkUrl = json.optString("mirrorUrl")
                githubApkUrl = json.optString("githubUrl")
                runOnUiThread {
                    splashHidden = true
                    splashView.visibility = View.GONE
                    offlineView.visibility = View.GONE
                    updateVersionText.text = "الإصدار " + latest
                    updateView.visibility = View.VISIBLE
                    updateView.bringToFront()
                    startOrReattachUpdateDownload()
                }
            }
        }.start()
    }

    private fun setUpdateLoading(loading: Boolean) {
        updateDownloadingRow.visibility = if (loading) View.VISIBLE else View.GONE
        updateLoadingLines.visibility = if (loading) View.VISIBLE else View.GONE
        updateLoadingAnimators.forEach { animator ->
            if (loading) { if (!animator.isStarted) animator.start() }
            else animator.cancel()
        }
    }

    private fun updatePrefs() = getSharedPreferences("madar_update", Context.MODE_PRIVATE)
    private fun updateApkFile(): File =
        File(File(getExternalFilesDir(null), "updates"), "MadarSB-v" + latestVersion + ".apk")

    // Forced update downloads automatically via DownloadManager: no
    // download button, continues in background if the user leaves the
    // page/app, and progress reattaches on return from the persisted id.
    private fun startOrReattachUpdateDownload() {
        if (latestVersion.isEmpty()) return
        val prefs = updatePrefs()
        if (prefs.getString("version", "") == latestVersion) {
            updateDownloadId = prefs.getLong("downloadId", -1L)
            updateSourceIndex = prefs.getInt("sourceIndex", 0)
            if (updateDownloadId > 0 && pollUpdateDownload()) return
            val existing = updateApkFile()
            if (existing.exists() && existing.length() > 0 && prefs.getBoolean("complete", false)) {
                onUpdateDownloadComplete(existing); return
            }
        }
        enqueueUpdateDownload(0)
    }

    private fun enqueueUpdateDownload(sourceIndex: Int) {
        val urls = listOf(mirrorApkUrl, githubApkUrl).filter { it.isNotEmpty() }
        if (urls.isEmpty()) return
        updateSourceIndex = ((sourceIndex % urls.size) + urls.size) % urls.size
        try {
            val dir = File(getExternalFilesDir(null), "updates").apply { mkdirs() }
            File(dir, "MadarSB-v" + latestVersion + ".apk").delete()
            val request = DownloadManager.Request(Uri.parse(urls[updateSourceIndex])).apply {
                setTitle("Madar " + latestVersion)
                setDescription("جارٍ تنزيل التحديث")
                setMimeType("application/vnd.android.package-archive")
                setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
                setAllowedOverMetered(true); setAllowedOverRoaming(true)
                setDestinationInExternalFilesDir(
                    this@MainActivity, null, "updates/MadarSB-v" + latestVersion + ".apk"
                )
            }
            val dm = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
            updateDownloadId = dm.enqueue(request)
            updatePrefs().edit().putString("version", latestVersion)
                .putLong("downloadId", updateDownloadId)
                .putInt("sourceIndex", updateSourceIndex)
                .putBoolean("complete", false).apply()
            installPromptShown = false
            showUpdateDownloading(0)
        } catch (e: Exception) {
            scheduleUpdateRetry()
        }
    }

    private fun showUpdateDownloading(pct: Int) {
        updateDownloading = true
        updateButton.visibility = View.GONE
        updateProgress.visibility = View.VISIBLE
        updateProgress.progress = pct
        updateStatusText.text = "جارٍ التنزيل " + pct + "%"
        setUpdateLoading(true)
        updateHandler.removeCallbacks(updatePoll)
        updateHandler.postDelayed(updatePoll, 500)
    }

    private fun scheduleUpdateRetry() {
        // Automatic retry/fallback: mirror -> GitHub -> mirror..., no button.
        updateDownloading = true
        setUpdateLoading(true)
        updateProgress.visibility = View.VISIBLE
        updateStatusText.text = "تعذر التنزيل، إعادة المحاولة تلقائيًا…"
        updateHandler.postDelayed({ enqueueUpdateDownload(updateSourceIndex + 1) }, 5000)
    }

    // Returns true if a persisted download was found and handled.
    private fun pollUpdateDownload(): Boolean {
        if (updateDownloadId <= 0) return false
        val dm = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
        val cursor = try {
            dm.query(DownloadManager.Query().setFilterById(updateDownloadId))
        } catch (e: Exception) { null } ?: return false
        cursor.use {
            if (!it.moveToFirst()) return false
            val status = it.getInt(it.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS))
            val downloaded = it.getLong(it.getColumnIndexOrThrow(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR))
            val total = it.getLong(it.getColumnIndexOrThrow(DownloadManager.COLUMN_TOTAL_SIZE_BYTES))
            when (status) {
                DownloadManager.STATUS_SUCCESSFUL -> {
                    val file = updateApkFile()
                    if (file.exists() && file.length() > 0) onUpdateDownloadComplete(file)
                    else scheduleUpdateRetry()
                }
                DownloadManager.STATUS_FAILED -> {
                    val urls = listOf(mirrorApkUrl, githubApkUrl).filter { u -> u.isNotEmpty() }
                    if (updateSourceIndex < urls.lastIndex) enqueueUpdateDownload(updateSourceIndex + 1)
                    else scheduleUpdateRetry()
                }
                else -> {
                    val pct = if (total > 0) ((downloaded * 100) / total).toInt().coerceIn(0, 100) else 0
                    if (!updateDownloading || updateDownloadingRow.visibility != View.VISIBLE) showUpdateDownloading(pct)
                    else {
                        updateProgress.progress = pct
                        updateStatusText.text = "جارٍ التنزيل " + pct + "%"
                    }
                }
            }
            return true
        }
    }

    private fun onUpdateDownloadComplete(file: File) {
        updateDownloading = false
        downloadedApk = file
        updatePrefs().edit().putBoolean("complete", true).apply()
        updateHandler.removeCallbacks(updatePoll)
        setUpdateLoading(false)
        updateProgress.visibility = View.VISIBLE
        updateProgress.progress = 100
        updateStatusText.text = "اكتمل التنزيل 100%"
        updateButtonText.text = "تثبيت الآن"
        updateButton.visibility = View.VISIBLE
        if (!installPromptShown) { installPromptShown = true; installApk(file) }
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
                "فعّل «السماح بتثبيت التطبيقات» لـ Madar ثم ارجع واكبس تثبيت الآن",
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
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
        } catch (e: Exception) {
            updateStatusText.text = "تعذر فتح التثبيت، حاول مرة أخرى"
        }
    }

    private fun requestNotificationPermission() {
        if (Build.VERSION.SDK_INT < 33) return
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
            == PackageManager.PERMISSION_GRANTED) return
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1001)
    }

    private fun fetchPushToken() {
        try {
            if (FirebaseApp.getApps(this).isEmpty()) return // config not added yet
            FirebaseMessaging.getInstance().token.addOnCompleteListener { task ->
                if (task.isSuccessful && !task.result.isNullOrEmpty()) {
                    pendingPushToken = task.result
                    injectPushToken()
                }
            }
        } catch (e: Exception) { /* push not configured yet */ }
    }

    private fun injectPushToken() {
        val token = pendingPushToken ?: MadarMessagingService.savedToken(this) ?: return
        if (!::webView.isInitialized) return
        webView.evaluateJavascript(
            "window.__madarPushToken && window.__madarPushToken(" +
                org.json.JSONObject.quote(token) + ")", null
        )
    }

    // External-notification destination, from our own notification
    // (madar_* extras) or from a system-displayed FCM notification tap
    // when the app was killed/backgrounded (data keys as extras).
    private fun deepLinkFrom(intent: Intent?): Array<String>? {
        if (intent == null) return null
        val link = intent.getStringExtra(MadarMessagingService.EXTRA_LINK)
            ?: intent.getStringExtra("link") ?: return null
        if (link.isEmpty()) return null
        val type = intent.getStringExtra(MadarMessagingService.EXTRA_TYPE)
            ?: intent.getStringExtra("type") ?: ""
        val title = intent.getStringExtra(MadarMessagingService.EXTRA_TITLE)
            ?: intent.getStringExtra("title") ?: ""
        val body = intent.getStringExtra(MadarMessagingService.EXTRA_BODY)
            ?: intent.getStringExtra("body") ?: ""
        return arrayOf(link, type, title, body)
    }

    private fun openDeepLink(parts: Array<String>) {
        if (!::webView.isInitialized) { pendingDeepLink = parts; return }
        val q = { v: String -> org.json.JSONObject.quote(v) }
        webView.evaluateJavascript(
            "window.__madarOpenDeepLink && window.__madarOpenDeepLink(" +
                q(parts[0]) + "," + q(parts[1]) + "," + q(parts[2]) + "," + q(parts[3]) + ")",
            null
        )
    }

    private fun openBell() {
        if (!::webView.isInitialized) return
        webView.evaluateJavascript(
            "window.__madarOpenBell && window.__madarOpenBell()", null
        )
    }

    // Invite link (?ref=CODE) opened in the app: the code pre-fills
    // the optional referral field and is kept for 30 days, exactly
    // like opening the link in the browser. Editable/removable.
    private fun referralCodeFrom(intent: Intent?): String? {
        val data = intent?.data ?: return null
        if (data.scheme != "https" || data.host != "compsaan.github.io") return null
        if (!(data.path ?: "").startsWith("/MadarSupabase")) return null
        val code = (data.getQueryParameter("ref")
            ?: data.getQueryParameter("referral")
            ?: data.getQueryParameter("invite") ?: "").trim().take(24)
        return code.ifEmpty { null }
    }

    private fun applyReferralCode(code: String) {
        if (!::webView.isInitialized) { pendingReferralCode = code; return }
        val q = org.json.JSONObject.quote(code)
        webView.evaluateJavascript(
            "(function(c){try{localStorage.setItem('madar_sb_referral_code'," +
                "JSON.stringify({code:c,at:Date.now()}));}catch(e){}" +
                "var i=document.getElementById('authReferral');" +
                "if(i){i.value=c;i.dispatchEvent(new Event('input',{bubbles:true}));}})(" + q + ")",
            null
        )
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        referralCodeFrom(intent)?.let { code ->
            if (pageLoaded) applyReferralCode(code) else pendingReferralCode = code
        }
        val deep = deepLinkFrom(intent)
        if (deep != null) openDeepLink(deep)
        else if (intent.getBooleanExtra(MadarMessagingService.EXTRA_OPEN_BELL, false)) openBell()
    }


    // Backup mirror is pinned to a published commit, never jsDelivr @main:
    // @main can stay stale for hours and would serve a pre-fix platform.
    // The built-in pin ships with the app; platform-mirror.json (updated on
    // every frontend publish) refreshes the cached pin for future fallbacks.
    private fun mirrorUrl(): String {
        val prefs = getSharedPreferences("madar_platform_store", Context.MODE_PRIVATE)
        val cached = prefs.getString("mirror_commit", "") ?: ""
        val commit = if (cached.matches(Regex("[0-9a-f]{7,40}"))) cached else MIRROR_COMMIT
        return MIRROR_PREFIX + commit + "/index.html"
    }

    // Refresh the mirror pin BEFORE probing/downloading the
    // platform, in the same background thread: the old code fired
    // this off in parallel and downloaded from the previous pin,
    // so on a network where only jsDelivr answers the probe read
    // the old pinned version, concluded "already newest" and the
    // edit never arrived. Sources race in parallel, the newest
    // publishedAt wins, a stale pin file never regresses the pin.
    // Returns true when at least one source answered.
    private fun refreshMirrorPinBlocking(): Boolean {
        val results = java.util.concurrent.LinkedBlockingQueue<Pair<String, Long>>()
        val threads = MIRROR_PIN_URLS.map { url ->
            Thread {
                try {
                    val conn = URL(url + "?t=" + System.currentTimeMillis())
                        .openConnection() as HttpURLConnection
                    conn.connectTimeout = 3500; conn.readTimeout = 3500
                    conn.setRequestProperty("Cache-Control", "no-cache")
                    conn.setRequestProperty("Pragma", "no-cache")
                    if (conn.responseCode == 200) {
                        val json = JSONObject(conn.inputStream.bufferedReader().readText())
                        val commit = json.optString("commit")
                        val rawAt = json.opt("publishedAt")
                        val publishedAt = when (rawAt) {
                            is Number -> rawAt.toLong()
                            is String -> rawAt.toLongOrNull() ?: try {
                                java.time.OffsetDateTime.parse(rawAt)
                                    .toInstant().toEpochMilli()
                            } catch (e: Exception) { 0L }
                            else -> 0L
                        }
                        if (commit.matches(Regex("[0-9a-f]{7,40}")) && publishedAt > 0L) {
                            results.offer(commit to publishedAt)
                        }
                    }
                } catch (e: Exception) { /* other sources may answer */ }
            }.apply { isDaemon = true; start() }
        }
        val prefs = getSharedPreferences("madar_platform_store", Context.MODE_PRIVATE)
        val knownAt = prefs.getLong("mirror_published_at", MIRROR_PIN_PUBLISHED_AT)
        var bestCommit = ""; var bestAt = 0L; var answered = false
        val deadline = System.currentTimeMillis() + 4000L
        var graceDeadline = Long.MAX_VALUE
        while (System.currentTimeMillis() < deadline &&
            System.currentTimeMillis() < graceDeadline) {
            val r = results.poll(200, java.util.concurrent.TimeUnit.MILLISECONDS)
            if (r != null) {
                answered = true
                if (r.second > bestAt) { bestCommit = r.first; bestAt = r.second }
                if (bestAt > knownAt && graceDeadline == Long.MAX_VALUE) {
                    graceDeadline = System.currentTimeMillis() + 500L
                }
            }
            if (threads.none { it.isAlive } && results.isEmpty()) break
        }
        if (bestAt > knownAt && bestCommit.isNotEmpty()) {
            prefs.edit().putString("mirror_commit", bestCommit)
                .putLong("mirror_published_at", bestAt).apply()
        }
        return answered
    }

    private fun schedulePlatformRetry() {
        if (platformUpdateRetries >= 6) return
        platformUpdateRetries++
        splashHandler.postDelayed({
            platformFetchInFlight = false
            lastPlatformCheckAt = 0L
            checkPlatformUpdateInBackground(force = true)
        }, 20000L)
    }

    // Radical anti-hang open: the platform copy embedded in the APK
    // (assets/platform/index.html) — or a newer copy previously
    // downloaded and stored on device — renders immediately with
    // the real platform origin as base URL, so localStorage, the
    // native session bridge and all data behave exactly as before.
    // First open after install/reinstall needs ZERO network for the
    // interface; GitHub hanging or a weak connection can no longer
    // strand the user on the splash. A newer platform is fetched in
    // the background (direct source first, mirror backup only) and
    // only replaces the stored copy atomically
    // after full download + validation. Cache is never cleared.
    private fun storedPlatformFile(): File =
        File(File(filesDir, "platform"), "index.html")

    private fun platformVersionOf(html: String): String =
        Regex("var V=\"([0-9]{8}u[0-9]+)\"").find(html)?.groupValues?.get(1) ?: ""

    private fun comparePlatformVersions(a: String, b: String): Int {
        fun parts(v: String): Pair<String, Int> {
            val m = Regex("([0-9]{8})u([0-9]+)").matchEntire(v) ?: return v to 0
            return m.groupValues[1] to (m.groupValues[2].toIntOrNull() ?: 0)
        }
        val (da, na) = parts(a); val (db, nb) = parts(b)
        if (da != db) return da.compareTo(db)
        return na - nb
    }

    private fun isValidPlatform(html: String): Boolean =
        html.length > 100000 && html.contains("__madarReady") &&
            platformVersionOf(html).isNotEmpty()

    private fun sha256(text: String): String =
        MessageDigest.getInstance("SHA-256")
            .digest(text.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }

    private fun saveStoredPlatform(html: String) {
        try {
            val dir = File(filesDir, "platform").apply { mkdirs() }
            val tmp = File(dir, "index.html.tmp")
            tmp.writeText(html, Charsets.UTF_8)
            val target = storedPlatformFile()
            if (!tmp.renameTo(target)) {
                target.writeText(html, Charsets.UTF_8); tmp.delete()
            }
        } catch (e: Exception) { /* embedded copy still opens */ }
    }

    private fun readEmbeddedPlatform(): String? = try {
        assets.open("platform/index.html").bufferedReader(Charsets.UTF_8).readText()
    } catch (e: Exception) { null }

    private fun bestLocalPlatform(): String? {
        val stored = try {
            val f = storedPlatformFile()
            if (f.exists()) f.readText(Charsets.UTF_8) else null
        } catch (e: Exception) { null }?.takeIf { isValidPlatform(it) }
        // Fast path: a stored copy at least as new as the embedded
        // one wins without reading the second 1.5MB file on the
        // main thread at every open.
        if (stored != null && comparePlatformVersions(
                platformVersionOf(stored), EMBEDDED_PLATFORM_VERSION) >= 0
        ) return stored
        val embedded = readEmbeddedPlatform()?.takeIf { isValidPlatform(it) }
        if (stored == null) return embedded
        if (embedded == null) return stored
        // Never regress: after an app upgrade the embedded copy may
        // be newer than the stored one; otherwise stored wins.
        return if (comparePlatformVersions(
                platformVersionOf(embedded), platformVersionOf(stored)) > 0
        ) { saveStoredPlatform(embedded); embedded } else stored
    }

    private fun loadEmbeddedPlatform() {
        val html = bestLocalPlatform()
        if (html == null) {
            // Should be impossible (asset ships in the APK); last
            // resort is the old remote load rather than a dead app.
            webView.loadUrl(PRIMARY_URL)
            return
        }
        currentPlatformHash = ""
        currentPlatformVersion = platformVersionOf(html)
        displayedPlatformVersion = currentPlatformVersion
        localPlatformHtml = html
        pageLoaded = true
        webView.settings.cacheMode = WebSettings.LOAD_DEFAULT
        // Intercepted locally in shouldInterceptRequest: zero
        // network for the platform document itself.
        val ref = pendingReferralCode
        webView.loadUrl(if (ref.isNullOrEmpty()) PRIMARY_URL
            else PRIMARY_URL + "?ref=" + android.net.Uri.encode(ref))
    }

    private fun loadPlatform() {
        triedMirror = false
        loadEmbeddedPlatform()
        // Start the tiny platform-version check immediately, in
        // parallel with first paint. It never gates the open: a
        // newer platform downloads and applies in the background.
        checkPlatformUpdateInBackground()
    }

    private var platformUpdateChecked = false
    @Volatile private var platformVersionCheckDone = false
    @Volatile private var platformCheckStartedAt = 0L
    @Volatile private var lastPlatformCheckAt = 0L
    @Volatile private var platformUpdateRetries = 0
    @Volatile private var platformFetchInFlight = false

    // Non-blocking: if the published platform changed since last launch,
    // clear the WebView cache and reload once so fixes arrive promptly
    // without slowing the normal cached open.
    //
    // The comparison fingerprint is a SHA-256 of the platform file's
    // own content — never a server header. The old ETag/Last-Modified
    // stamp changed on every request even when the file was identical,
    // so the app believed a new platform existed at every open and
    // reloaded with a flash every time. Content bytes do not lie:
    // same file, same hash, no reload.
    // Background platform refresh, fully non-blocking: direct
    // source first, mirror backup only. The stored copy is
    // replaced atomically only after the whole new file arrived
    // and validated, and never by an older version (a stale
    // mirror pin cannot downgrade). It then applies in this
    // session from a safe screen — no splash cover during use,
    // no cache clear, session untouched.
    private val platformFetchConns =
        java.util.Collections.synchronizedList(mutableListOf<HttpURLConnection>())

    private fun fetchPlatform(url: String): String? {
        return try {
            val fetchUrl = if (url.contains("github.io") ||
                url.contains("raw.githubusercontent.com")) {
                url + "?t=" + System.currentTimeMillis()
            } else url
            val conn = URL(fetchUrl).openConnection() as HttpURLConnection
            platformFetchConns.add(conn)
            conn.connectTimeout = 6000; conn.readTimeout = 30000
            conn.setRequestProperty("Cache-Control", "no-cache")
            conn.setRequestProperty("Pragma", "no-cache")
            conn.setRequestProperty("Accept-Encoding", "gzip")
            if (conn.responseCode != 200) return null
            val raw = conn.inputStream
            val stream = if ((conn.contentEncoding ?: "").contains("gzip", true)) {
                GZIPInputStream(raw)
            } else raw
            val html = stream.bufferedReader(Charsets.UTF_8).readText()
            if (isValidPlatform(html)) html else null
        } catch (e: Exception) { null }
    }

    // Tiny version probe first (platform-version.json, ~30 bytes).
    // Direct sources are asked first; the mirror is backup only,
    // consulted when no direct source answers. Within a source
    // group the NEWEST answer wins, never the first: a CDN/proxy
    // cache can answer instantly with yesterday's version while
    // the fresh source is still in flight.
    private fun fetchPublishedPlatformVersion(
        urls: List<String>, deadlineMs: Long
    ): String {
        val results = java.util.concurrent.LinkedBlockingQueue<String>()
        val threads = urls.map { url ->
            Thread {
                try {
                    val conn = URL(url + "?t=" + System.currentTimeMillis())
                        .openConnection() as HttpURLConnection
                    conn.connectTimeout = 4000; conn.readTimeout = 4000
                    conn.setRequestProperty("Cache-Control", "no-cache")
                    conn.setRequestProperty("Pragma", "no-cache")
                    if (conn.responseCode == 200) {
                        val v = JSONObject(
                            conn.inputStream.bufferedReader().readText()
                        ).optString("version")
                        if (v.isNotEmpty()) results.offer(v)
                    }
                } catch (e: Exception) { /* other sources may answer */ }
            }.apply { isDaemon = true; start() }
        }
        var best = ""
        val deadline = System.currentTimeMillis() + deadlineMs
        // Collect briefly: stop early once every source answered or
        // an answer newer than what is displayed is in hand and the
        // remaining sources have had a short grace period.
        var graceDeadline = Long.MAX_VALUE
        while (System.currentTimeMillis() < deadline &&
            System.currentTimeMillis() < graceDeadline) {
            val v = results.poll(200, java.util.concurrent.TimeUnit.MILLISECONDS)
            if (v != null) {
                if (best.isEmpty() || comparePlatformVersions(v, best) > 0) best = v
                if (comparePlatformVersions(best, displayedPlatformVersion) > 0 &&
                    graceDeadline == Long.MAX_VALUE) {
                    graceDeadline = System.currentTimeMillis() + 600L
                }
            }
            if (threads.none { it.isAlive } && results.isEmpty()) break
        }
        return best
    }

    private fun checkPlatformUpdateInBackground(force: Boolean = false) {
        if (platformFetchInFlight) return
        val now = System.currentTimeMillis()
        if (platformUpdateChecked && !force) return
        // Re-checks on resume are throttled, never spammed.
        if (force && now - lastPlatformCheckAt < 10000L) return
        platformUpdateChecked = true
        platformFetchInFlight = true
        platformCheckStartedAt = now
        lastPlatformCheckAt = now
        Thread {
            try {
                // Refresh the mirror pin in parallel from the very
                // start: previously, when the direct version probe
                // answered, the pin was never refreshed before the
                // download, so the mirror source still pointed at
                // the previous publish and its copy was rejected as
                // stale — on a network where only the mirror answers
                // the edit then never arrived.
                Thread {
                    try { refreshMirrorPinBlocking() } catch (e: Exception) { }
                }.apply { isDaemon = true; start() }
                // Direct source first: Pages + raw GitHub. The
                // mirror pin is refreshed and the mirror probed
                // ONLY when no direct source answers, so a stale
                // mirror can never delay or mask a fresh publish.
                var target = fetchPublishedPlatformVersion(
                    listOf(
                        PRIMARY_URL + "platform-version.json",
                        "https://raw.githubusercontent.com/compsaan/MadarSupabase/main/platform-version.json"
                    ), 3000L
                )
                var trustedAnswer = target.isNotEmpty()
                if (target.isEmpty()) {
                    val pinAnswered = refreshMirrorPinBlocking()
                    target = fetchPublishedPlatformVersion(
                        listOf(
                            mirrorUrl().removeSuffix("index.html") +
                                "platform-version.json",
                            "https://cdn.jsdelivr.net/gh/compsaan/MadarSupabase@main/platform-version.json"
                        ), 4000L
                    )
                    trustedAnswer = pinAnswered && target.isNotEmpty()
                }
                platformVersionCheckDone = true
                if (target.isNotEmpty() &&
                    comparePlatformVersions(target, currentPlatformVersion) <= 0
                ) {
                    // "Already newest" from an untrusted answer
                    // (mirror only, pin unrefreshed) is retried in
                    // this session; a direct answer is trusted and
                    // the minute recheck catches the next publish.
                    if (!trustedAnswer) schedulePlatformRetry()
                    else Thread {
                        // Keep the fallback pin fresh in the
                        // background, never delaying the check.
                        try { refreshMirrorPinBlocking() }
                        catch (e: Exception) { }
                    }.apply { isDaemon = true; start() }
                    return@Thread
                }
                // A newer platform exists (or the probe failed):
                // download it from fresh sources in parallel. Only
                // a copy at least as new as the target is accepted;
                // a stale mirror answer is ignored and the wait
                // continues for the other sources — first VALID
                // AND NEW copy wins, never first answer.
                val results = java.util.concurrent.LinkedBlockingQueue<String>()
                // Staggered, direct first: parallel downloads of
                // the same 1.5MB file on a weak connection split
                // the bandwidth and all crawl. Start the direct
                // source, add raw GitHub only if it has not
                // delivered within a few seconds, then the mirror
                // as backup; disconnect the losers.
                // The mirror URL is resolved lazily when its turn
                // comes, after the parallel pin refresh above has
                // had time to land, never captured stale up front.
                val urls = listOf<() -> String>(
                    { PRIMARY_URL },
                    { "https://raw.githubusercontent.com/compsaan/MadarSupabase/main/index.html" },
                    { mirrorUrl() },
                    { "https://cdn.jsdelivr.net/gh/compsaan/MadarSupabase@main/index.html" }
                )
                val threads = mutableListOf<Thread>()
                var html: String? = null
                val deadline = System.currentTimeMillis() + 90000L
                var nextSource = 0
                var nextSourceAt = 0L
                while (html == null && System.currentTimeMillis() < deadline) {
                    if (nextSource < urls.size &&
                        System.currentTimeMillis() >= nextSourceAt) {
                        val url = urls[nextSource++]()
                        threads.add(
                            Thread { fetchPlatform(url)?.let { results.offer(it) } }
                                .apply { isDaemon = true; start() })
                        nextSourceAt = System.currentTimeMillis() +
                            if (nextSource == 1) 4000L else 6000L
                    }
                    val candidate = results.poll(
                        500, java.util.concurrent.TimeUnit.MILLISECONDS) ?: continue
                    val v = platformVersionOf(candidate)
                    val acceptable = if (target.isNotEmpty()) {
                        comparePlatformVersions(v, target) >= 0
                    } else {
                        comparePlatformVersions(v, currentPlatformVersion) > 0
                    }
                    if (acceptable) html = candidate
                }
                synchronized(platformFetchConns) {
                    platformFetchConns.forEach { try { it.disconnect() } catch (e: Exception) {} }
                    platformFetchConns.clear()
                }
                threads.forEach { it.interrupt() }
                val newHtml = html
                if (newHtml == null) {
                    // A newer platform exists but the download did
                    // not land (weak network): retry shortly in the
                    // same session instead of waiting for a reopen
                    // the user may not do.
                    if (comparePlatformVersions(target, displayedPlatformVersion) > 0 ||
                        target.isEmpty()) {
                        schedulePlatformRetry()
                    }
                    return@Thread
                }
                platformUpdateRetries = 0
                val version = platformVersionOf(newHtml)
                val hash = sha256(newHtml)
                if (currentPlatformHash.isEmpty()) {
                    localPlatformHtml?.let { currentPlatformHash = sha256(it) }
                }
                if (hash == currentPlatformHash) return@Thread
                saveStoredPlatform(newHtml)
                localPlatformHtml = newHtml
                currentPlatformHash = hash
                currentPlatformVersion = version
                val prefs = getSharedPreferences("madar_platform_store", Context.MODE_PRIVATE)
                prefs.edit().putString("platform_content_hash", hash).apply()
                runOnUiThread { applyPendingPlatformIfSafe() }
            } catch (e: Exception) { /* embedded/stored copy stays */ }
            finally {
                platformVersionCheckDone = true
                platformFetchInFlight = false
            }
        }.start()
    }

    // Apply a downloaded newer platform in this session, every
    // version, without stopping the user: behind the splash while
    // it is still up at first open; during use only from a safe
    // screen (home/welcome, no sheet open, not typing), silently
    // with no splash cover — session untouched (native storage),
    // instant re-entry from the local copy. Mid-flow (deposit,
    // KYC, transfer...) it waits and retries shortly; the stored
    // copy also applies on the next open regardless.
    private fun applyPendingPlatformIfSafe() {
        if (!::webView.isInitialized || !::updateView.isInitialized) return
        if (updateView.visibility == View.VISIBLE) return
        if (comparePlatformVersions(
                currentPlatformVersion, displayedPlatformVersion) <= 0) return
        if (!splashHidden && !splashHideRequested) {
            showSplashCover()
            loadEmbeddedPlatform()
            return
        }
        webView.evaluateJavascript(PLATFORM_SAFE_JS) { result ->
            if (updateView.visibility == View.VISIBLE) return@evaluateJavascript
            if (comparePlatformVersions(
                    currentPlatformVersion, displayedPlatformVersion) <= 0
            ) return@evaluateJavascript
            if (result != null && result.contains("yes")) {
                suppressNextSplashCover = true
                loadEmbeddedPlatform()
            } else if (!pendingApplyRetryScheduled) {
                pendingApplyRetryScheduled = true
                splashHandler.postDelayed({
                    pendingApplyRetryScheduled = false
                    applyPendingPlatformIfSafe()
                }, 15000L)
            }
        }
    }

    private fun hasConnection(): Boolean {
        val cm = getSystemService(ConnectivityManager::class.java)
        val network = cm.activeNetwork ?: return false
        val caps = cm.getNetworkCapabilities(network) ?: return false
        return caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
    }

    // Track real IME visibility two native ways (WindowInsets IME type,
    // and the visible-display-frame shrink that works with adjustResize
    // on OEMs that report insets late), coordinated with the page's
    // focused-editable report through the JS bridge.
    private fun installKeyboardTracking(root: View) {
        ViewCompat.setOnApplyWindowInsetsListener(root) { _, insets ->
            val ime = insets.getInsets(WindowInsetsCompat.Type.ime())
            imeVisibleByInsets =
                insets.isVisible(WindowInsetsCompat.Type.ime()) && ime.bottom > 0
            insets
        }
        try {
            ViewCompat.setOnApplyWindowInsetsListener(window.decorView) { _, insets ->
                val ime = insets.getInsets(WindowInsetsCompat.Type.ime())
                imeVisibleByInsets =
                    insets.isVisible(WindowInsetsCompat.Type.ime()) && ime.bottom > 0
                insets
            }
            ViewCompat.requestApplyInsets(root)
        } catch (e: Exception) { /* page-side decision still governs */ }
        root.viewTreeObserver.addOnGlobalLayoutListener {
            val rect = Rect()
            root.getWindowVisibleDisplayFrame(rect)
            val screenHeight = root.rootView.height
            if (screenHeight > 0) {
                val hidden = screenHeight - rect.bottom
                imeVisibleByFrame = hidden > screenHeight * 0.15
            }
        }
    }

    private fun keyboardOpen(): Boolean {
        if (System.currentTimeMillis() < suppressImeVisibleUntil) return false
        if (imeVisibleByInsets || imeVisibleByFrame) return true
        // Fallback for OEMs where neither native signal fires: the page
        // reports an editable focused AND the visual viewport shrunk
        // like a keyboard opened. Focus alone is NOT enough (user may
        // have swiped the keyboard away; then back must navigate).
        return editableFocused && jsKeyboardLikely
    }

    private fun dismissKeyboardOnly() {
        // Optimistically clear every signal so a quick second back
        // navigates instead of re-dismissing a closing keyboard.
        suppressImeVisibleUntil = System.currentTimeMillis() + 450L
        imeVisibleByInsets = false
        imeVisibleByFrame = false
        jsKeyboardLikely = false
        editableFocused = false
        try {
            WindowInsetsControllerCompat(window, webView)
                .hide(WindowInsetsCompat.Type.ime())
        } catch (e: Exception) { /* fall through to IMM */ }
        try {
            val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
            imm.hideSoftInputFromWindow(webView.windowToken, 0)
            currentFocus?.windowToken?.let { imm.hideSoftInputFromWindow(it, 0) }
        } catch (e: Exception) { /* already hidden */ }
        // Blur the page input too, so the keyboard does not reopen and
        // the next back is a plain navigation back. Screen unchanged.
        webView.evaluateJavascript(
            "window.__madarBlurEditable && window.__madarBlurEditable()", null
        )
    }

    private fun handleBack() {
        // Forced update: back never bypasses the update screen.
        if (::updateView.isInitialized && updateView.visibility == View.VISIBLE) return
        if (offlineView.visibility == View.VISIBLE) { confirmExit(); return }
        // Deterministic: the PAGE decides. An editable focused means
        // this back closes ONLY the keyboard (page blurs it, native
        // hides the IME) and stays on the same screen — regardless of
        // OEM IME-inset/viewport signals, which intermittently never
        // fired on the user's phone (adjustResize + gesture nav), so
        // back navigated with the keyboard still open. The next back,
        // with nothing focused, navigates. Native signals remain only
        // as a fallback if the page script is not ready yet.
        webView.evaluateJavascript("window.__madarBack ? window.__madarBack() : 'nojs'") { result ->
            when {
                result != null && result.contains("keyboard") -> dismissKeyboardOnly()
                result != null && result.contains("handled") -> { /* navigated in page */ }
                result != null && result.contains("root") -> confirmExit()
                keyboardOpen() -> dismissKeyboardOnly()
                else -> confirmExit()
            }
        }
    }

    private fun confirmExit() {
        val now = System.currentTimeMillis()
        if (now - lastBackPress < 2000) {
            finish()
        } else {
            lastBackPress = now
            Toast.makeText(this, "اضغط مرة أخرى للخروج", Toast.LENGTH_SHORT).show()
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        webView.saveState(outState)
    }

    override fun onResume() {
        super.onResume()
        // Returning from background must also pick up a platform
        // published meanwhile (throttled inside), and apply one
        // downloaded earlier but deferred for a safe screen.
        if (pageLoaded) {
            applyPendingPlatformIfSafe()
            checkPlatformUpdateInBackground(force = true)
        }
        if (::updateView.isInitialized && updateView.visibility == View.VISIBLE && latestVersion.isNotEmpty()) {
            if (!pollUpdateDownload()) startOrReattachUpdateDownload()
        }
    }

    override fun onDestroy() {
        try { unregisterReceiver(updateReceiver) } catch (e: Exception) { }
        updateHandler.removeCallbacks(updatePoll)
        splashHandler.removeCallbacks(platformRecheck)
        try {
            getSystemService(ConnectivityManager::class.java)
                .unregisterNetworkCallback(networkCallback)
        } catch (e: Exception) { /* already unregistered */ }
        webView.destroy()
        super.onDestroy()
    }

    // Native session storage: token in app SharedPreferences, independent
    // of WebView origin (Pages vs mirror) and cache. Cleared only by the
    // platform on explicit logout / server-confirmed expiry.
    inner class SessionBridge(private val ctx: Context) {
        private fun prefs() = ctx.getSharedPreferences("madar_session_store", Context.MODE_PRIVATE)
        @JavascriptInterface fun startGoogleSignIn(nonce: String) {
            // Explicit button flow only: GetSignInWithGoogleOption opens the
            // account chooser immediately on tap. The GetGoogleIdOption
            // bottom-sheet flow is intentionally NOT tried first: on this
            // device/Play-services combination it never presented UI and
            // never returned, so the fallback was unreachable and the web
            // button stayed on its loading indicator.
            if (!googleSignInInFlight.compareAndSet(false, true)) return
            runOnUiThread {
                lifecycleScope.launch {
                    fun reportError(code: String, detail: String) {
                        val safeDetail = detail.replace(Regex("[\\r\\n]"), " ").take(240)
                        android.util.Log.w("MadarGoogle", "$code: $safeDetail")
                        if (!isFinishing && !isDestroyed) {
                            webView.evaluateJavascript(
                                "window.__madarGoogleError && window.__madarGoogleError(" +
                                    JSONObject.quote(code) + "," + JSONObject.quote(safeDetail) + ")", null
                            )
                        }
                    }
                    try {
                        if (nonce.isBlank()) {
                            reportError("missing_nonce", "empty nonce from platform")
                            return@launch
                        }
                        if (isFinishing || isDestroyed) {
                            reportError("activity_not_ready", "activity finishing or destroyed")
                            return@launch
                        }
                        val playServicesOk = try {
                            val info = packageManager.getPackageInfo("com.google.android.gms", 0)
                            info.applicationInfo?.enabled == true
                        } catch (e: Exception) { false }
                        if (!playServicesOk) {
                            reportError(
                                "play_services_unavailable",
                                "Google Play services missing or disabled"
                            )
                            return@launch
                        }
                        val option = GetSignInWithGoogleOption.Builder(GOOGLE_WEB_CLIENT_ID)
                            .setNonce(nonce)
                            .build()
                        val request = GetCredentialRequest.Builder()
                            .addCredentialOption(option)
                            .build()
                        // Hard native ceiling: even if Play services never
                        // presents UI and never calls back, control returns
                        // to the page and the button is restored.
                        val result = withTimeoutOrNull(60_000L) {
                            CredentialManager.create(this@MainActivity)
                                .getCredential(this@MainActivity, request)
                        }
                        if (result == null) {
                            reportError(
                                "timeout",
                                "no account selection within 60s (chooser did not open or was left open)"
                            )
                            return@launch
                        }
                        val credential = result.credential
                        if (credential.type != GoogleIdTokenCredential.TYPE_GOOGLE_ID_TOKEN_CREDENTIAL) {
                            reportError("unexpected_credential", credential.type)
                            return@launch
                        }
                        val token = GoogleIdTokenCredential.createFrom(credential.data).idToken
                        if (!isFinishing && !isDestroyed) {
                            webView.evaluateJavascript(
                                "window.__madarGoogleCredential && window.__madarGoogleCredential(" +
                                    JSONObject.quote(token) + ")", null
                            )
                        }
                    } catch (e: GetCredentialCancellationException) {
                        reportError("cancelled", e.javaClass.simpleName + ": " + e.message)
                    } catch (e: GetCredentialException) {
                        // e.type is the stable diagnostic (e.g.
                        // android.credentials.GetCredentialException.TYPE_NO_CREDENTIAL);
                        // surface it to the page instead of a bare "failed".
                        reportError(e.type ?: "get_credential_failed", e.message ?: "")
                    } catch (e: Exception) {
                        reportError("failed", e.javaClass.simpleName + ": " + e.message)
                    } finally {
                        googleSignInInFlight.set(false)
                    }
                }
            }
        }
        // Page reports focused editable + visual-viewport shrink so back
        // can tell "keyboard open" from "input focused, keyboard swiped
        // away" even when OEM IME insets are unreliable.
        @JavascriptInterface fun setKeyboardState(focused: Boolean, likely: Boolean) {
            editableFocused = focused
            jsKeyboardLikely = likely
            if (focused && likely) suppressImeVisibleUntil = 0L
        }
        // External share sheet (WhatsApp/Telegram/etc.) for the referral
        // invite; WebView has no navigator.share, so the platform calls
        // this bridge from its share button.
        @JavascriptInterface fun shareText(title: String, text: String) {
            runOnUiThread {
                try {
                    val send = Intent(Intent.ACTION_SEND).apply {
                        type = "text/plain"
                        putExtra(Intent.EXTRA_SUBJECT, title)
                        putExtra(Intent.EXTRA_TEXT, text)
                    }
                    startActivity(Intent.createChooser(send, title))
                } catch (e: Exception) { }
            }
        }
        @JavascriptInterface fun getDeviceId(): String { val p=ctx.getSharedPreferences("madar_device_store", Context.MODE_PRIVATE); var id=p.getString("device_id","") ?: ""; if(id.isEmpty()){ id=java.util.UUID.randomUUID().toString(); p.edit().putString("device_id",id).apply() }; return id }
        @JavascriptInterface fun getSessionToken(): String = prefs().getString("token", "") ?: ""
        @JavascriptInterface fun setSessionToken(token: String) {
            prefs().edit().putString("token", token).apply()
        }
        @JavascriptInterface fun clearSessionToken() {
            prefs().edit().remove("token").apply()
        }
    }

    companion object {
        @Volatile var pendingPushToken: String? = null
        private const val GOOGLE_WEB_CLIENT_ID =
            "895591761026-1f85iv8m66vf4g11ph4rld3rtvegr4ci.apps.googleusercontent.com"
        private const val PRIMARY_URL = "https://compsaan.github.io/MadarSupabase/"
        // Version of assets/platform/index.html shipped in this APK.
        private const val EMBEDDED_PLATFORM_VERSION = "20270102u30"
        private const val MIRROR_PREFIX =
            "https://cdn.jsdelivr.net/gh/compsaan/MadarSupabase@"
        // Latest published main commit at build time; refresh via
        // hidden_files/update-mirror-pin.py before each real release.
        private const val MIRROR_COMMIT = "dd5738295bd964d9799c835d0f90accdfcc6e554"
        private const val MIRROR_PIN_PUBLISHED_AT = 1798894542118L
        private val MIRROR_PIN_URLS = listOf(
            "https://compsaan.github.io/MadarSupabase/platform-mirror.json",
            "https://raw.githubusercontent.com/compsaan/MadarSupabase/main/platform-mirror.json",
            "https://cdn.jsdelivr.net/gh/compsaan/MadarSupabase@main/platform-mirror.json"
        )
        // Built and published from the MadarInvest repo (its signing
        // secrets live there), under SB-specific names that never clash
        // with the current Madar app's app-version.json / downloads.
        private val DIRECT_VERSION_URLS = listOf(
            "https://compsaan.github.io/MadarInvest/app-version-sb.json",
            "https://raw.githubusercontent.com/compsaan/MadarInvest/main/app-version-sb.json"
        )
        private const val MIRROR_VERSION_URL =
            "https://cdn.jsdelivr.net/gh/compsaan/MadarInvest@main/app-version-sb.json"

        // Safe-to-apply probe: home/welcome only, no sheet open,
        // not typing in a field.
        private const val PLATFORM_SAFE_JS = """
            (function() {
              var s = document.querySelector('.screen.active');
              if (!s || (s.id !== 'screen-home' &&
                  s.id !== 'screen-welcome')) return 'no';
              if (document.querySelector('.sheet-backdrop.show'))
                return 'no';
              var a = document.activeElement;
              if (a && /INPUT|TEXTAREA|SELECT/.test(a.tagName))
                return 'no';
              return 'yes';
            })()
        """

        // Painted-platform probe: boot done, web boot-lines and web
        // splash gone, and an active screen with real size. Combined
        // with postVisualStateCallback this means the platform frame
        // is actually on screen before the native splash lifts.
        private const val PLATFORM_PAINTED_JS = """
            (function() {
              if (!window.__madarReady) return 'no';
              var boot = document.getElementById('madar-boot-loading');
              if (boot && getComputedStyle(boot).display !== 'none') return 'no';
              var sp = document.getElementById('madar-splash');
              // In-app the web splash is display:none from the first
              // script and, signed out, is never removed or given
              // .hide — it must count as gone, or this probe never
              // passes and the native splash waits out its ceiling.
              if (sp && !sp.classList.contains('hide') &&
                  getComputedStyle(sp).display !== 'none' &&
                  getComputedStyle(sp).visibility !== 'hidden' &&
                  getComputedStyle(sp).opacity !== '0') return 'no';
              var active = document.querySelector('.screen.active');
              if (!active) return 'no';
              var r = active.getBoundingClientRect();
              return (r.width > 0 && r.height > 0) ? 'yes' : 'no';
            })()
        """

        // Delegates phone back to the platform's own navigation (one back system):
        // open sheet first, then platform history, root only at welcome/home.
        private const val BACK_BRIDGE_JS = """
            (function() {
              if (window.__madarKeyboardBridgeInstalled) return;
              window.__madarKeyboardBridgeInstalled = true;
              var baseline = 0;
              function viewH() {
                return (window.visualViewport && window.visualViewport.height) ||
                  window.innerHeight || 0;
              }
              function editable(el) {
                if (!el) return false;
                if (el.isContentEditable) return true;
                var tag = (el.tagName || '').toUpperCase();
                if (tag === 'TEXTAREA' || tag === 'SELECT') return true;
                if (tag !== 'INPUT') return false;
                var t = (el.type || 'text').toLowerCase();
                return ['checkbox','radio','button','submit','reset','file','hidden','image'].indexOf(t) < 0;
              }
              function report() {
                var focused = editable(document.activeElement);
                var h = viewH();
                if (!focused && h > baseline) baseline = h;
                var likely = focused && baseline > 0 && h > 0 && h < baseline * 0.82;
                try {
                  if (window.MadarNative && MadarNative.setKeyboardState)
                    MadarNative.setKeyboardState(focused, likely);
                } catch (e) {}
              }
              window.__madarBlurEditable = function() {
                try {
                  if (editable(document.activeElement)) document.activeElement.blur();
                } catch (e) {}
                report();
              };
              document.addEventListener('focusin', function() {
                report(); setTimeout(report, 350);
              }, true);
              document.addEventListener('focusout', function() {
                setTimeout(report, 60);
              }, true);
              window.addEventListener('resize', report);
              if (window.visualViewport)
                window.visualViewport.addEventListener('resize', report);
              window.addEventListener('orientationchange', function() {
                baseline = 0; setTimeout(report, 350);
              });
              report();
            window.__madarBack = function() {
              try {
                if (editable(document.activeElement)) {
                  document.activeElement.blur(); report(); return 'keyboard';
                }
                var sheet = document.getElementById('actionSheet');
                if (sheet && sheet.classList.contains('show')) { closeSheet(); return 'handled'; }
                if (typeof state !== 'undefined' && state.history && state.history.length > 0) {
                  goBack(); return 'handled';
                }
                var screen = (typeof state !== 'undefined' && state.screen) || 'welcome';
                if (screen !== 'welcome' && screen !== 'home') { goBack(); return 'handled'; }
              } catch (e) {}
              return 'root';
            };
            })();
        """
    }
}
