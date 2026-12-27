package com.baozaifan.app

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.graphics.Rect
import android.graphics.YuvImage
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.ExifInterface
import android.media.Image
import android.media.ImageReader
import android.graphics.ImageFormat
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.location.Geocoder
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.net.Uri
import android.os.Build
import android.os.Looper
import android.os.Environment
import android.os.Handler
import android.os.HandlerThread
import android.provider.MediaStore
import android.provider.OpenableColumns
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

class MainActivity : FlutterActivity() {
    private var pendingResult: MethodChannel.Result? = null
    private var pendingMode: String = ""
    private var pendingAudioPermission: MethodChannel.Result? = null
    private var pendingPhotoFile: File? = null

    private var recorder: MediaRecorder? = null
    private var recordFile: File? = null
    private var recordStartedAt: Long = 0L
    private var player: MediaPlayer? = null

    // ---- 音视频通话：音频采集 / 播放 ----
    @Volatile private var callRecording = false
    private var callAudioRecord: AudioRecord? = null
    private var callAudioTrack: AudioTrack? = null
    private var callReadThread: Thread? = null
    private var callWriteThread: Thread? = null
    private val callAudioLock = Any()
    private val callAudioReadQueue = ArrayDeque<ByteArray>()
    private val callAudioWriteQueue = LinkedBlockingQueue<ByteArray>()
    private var pendingCallAudioResult: MethodChannel.Result? = null

    // ---- 音视频通话：摄像头采集 ----
    @Volatile private var cameraCapturing = false
    private var cameraDevice: CameraDevice? = null
    private var cameraSession: CameraCaptureSession? = null
    private var imageReader: ImageReader? = null
    private var cameraThread: HandlerThread? = null
    private var cameraHandler: Handler? = null
    @Volatile private var latestVideoFrame: ByteArray? = null
    @Volatile private var videoFrameSeq = 0L
    private var lastReadVideoSeq = 0L
    private var pendingCameraResult: MethodChannel.Result? = null
    private var pendingLocationResult: MethodChannel.Result? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val handler = MethodChannel.MethodCallHandler { call, result ->
            handleCall(call, result)
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "baozaifan/image_picker")
            .setMethodCallHandler(handler)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "baozaifan/voice")
            .setMethodCallHandler(handler)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "baozaifan/location")
            .setMethodCallHandler(handler)
    }

    private fun handleCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pickImage" -> startPick("image", result)
            "pickFile" -> startPick("file", result)
            "takePhoto" -> startCamera(result)
            "saveFile" -> {
                val name = call.argument<String>("name") ?: "file"
                val bytes = call.argument<ByteArray>("bytes")
                if (bytes == null) {
                    result.error("bad_args", "缺少文件内容", null)
                } else {
                    try {
                        result.success(saveToDownloads(name, bytes))
                    } catch (e: Exception) {
                        result.error("save", e.message ?: "保存失败", null)
                    }
                }
            }
            "startRecord" -> startRecord(result)
            "stopRecord" -> stopRecord(result)
            "playVoice" -> playVoice(call.argument<String>("path"), result)
            "stopVoice" -> stopVoice(result)
            "notify" -> {
                val title = call.argument<String>("title") ?: "煲仔饭"
                val body = call.argument<String>("body") ?: ""
                showNotification(title, body, result)
            }
            "startCallAudio" -> startCallAudio(result)
            "stopCallAudio" -> { stopCallAudioInternal(); result.success(null) }
            "readCallAudio" -> readCallAudio(result)
            "playCallAudio" -> {
                val bytes = call.argument<ByteArray>("bytes")
                if (bytes != null && callAudioTrack != null) callAudioWriteQueue.offer(bytes)
                result.success(null)
            }
            "startCallVideo" -> startCallVideo(result)
            "stopCallVideo" -> { stopCallVideoInternal(); result.success(null) }
            "readCallVideoFrame" -> readCallVideoFrame(result)
            "getLocation" -> getLocation(result)
            "openUrl" -> openUrl(call.argument<String>("url"), result)
            else -> result.notImplemented()
        }
    }

    // ---------- 文件 / 图片选择与保存 ----------

    private fun startPick(mode: String, result: MethodChannel.Result) {
        if (pendingResult != null) {
            result.error("busy", "已有一个选择文件的窗口打开", null)
            return
        }
        pendingResult = result
        pendingMode = mode
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = if (mode == "image") "image/*" else "*/*"
        }
        try {
            startActivityForResult(intent, REQ_PICK)
        } catch (e: Exception) {
            pendingResult = null
            result.error("unavailable", e.message ?: "无法打开文件选择器", null)
        }
    }

    private fun startCamera(result: MethodChannel.Result) {
        if (pendingResult != null) {
            result.error("busy", "已有一个选择窗口打开", null)
            return
        }
        try {
            val file = File(cacheDir, "baozaifan_photo_${System.currentTimeMillis()}.jpg")
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            pendingResult = result
            pendingMode = "camera"
            pendingPhotoFile = file
            val intent = Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                putExtra(MediaStore.EXTRA_OUTPUT, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            }
            startActivityForResult(intent, REQ_PICK)
        } catch (e: Exception) {
            pendingResult = null
            pendingMode = ""
            pendingPhotoFile = null
            result.error("camera", e.message ?: "无法打开相机", null)
        }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_PICK) return
        val result = pendingResult ?: return
        val mode = pendingMode
        pendingResult = null
        pendingMode = ""
        if (resultCode != RESULT_OK) {
            pendingPhotoFile = null
            result.success(null)
            return
        }
        if (mode == "camera") {
            val file = pendingPhotoFile
            pendingPhotoFile = null
            if (file == null || !file.exists() || file.length() == 0L) {
                result.error("camera", "拍照取消或失败", null)
                return
            }
            try {
                val bytes = readPhotoWithOrientation(file)
                if (bytes.size > MAX_FILE_BYTES) {
                    result.error("too_large", "图片太大", null)
                } else {
                    result.success(bytes)
                }
            } catch (e: Exception) {
                result.error("read", e.message ?: "读取照片失败", null)
            }
            return
        }
        val uri = data?.data
        if (uri == null) {
            result.success(null)
            return
        }
        try {
            val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
            if (bytes == null) {
                result.error("read", "无法读取文件", null)
            } else if (bytes.size > MAX_FILE_BYTES) {
                result.error("too_large", "文件太大", null)
            } else if (mode == "image") {
                result.success(bytes)
            } else {
                val name = queryDisplayName(uri) ?: "file"
                result.success(mapOf("name" to name, "bytes" to bytes))
            }
        } catch (e: Exception) {
            result.error("read", e.message ?: "读取文件失败", null)
        }
    }

    private fun queryDisplayName(uri: Uri): String? {
        try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (idx >= 0) return cursor.getString(idx)
                    }
                }
        } catch (_: Exception) {
        }
        return uri.lastPathSegment
    }

    private fun saveToDownloads(name: String, bytes: ByteArray): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, name)
                put(MediaStore.Downloads.MIME_TYPE, "application/octet-stream")
                put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
            }
            val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("无法创建下载文件")
            contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
                ?: throw IllegalStateException("无法写入下载文件")
            return "下载/$name"
        }
        val dir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        if (!dir.exists()) dir.mkdirs()
        val file = File(dir, name)
        file.writeBytes(bytes)
        return file.absolutePath
    }

    // ---------- 语音录制 / 播放 ----------

    private fun startRecord(result: MethodChannel.Result) {
        if (recorder != null) {
            result.success(null)
            return
        }
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            pendingAudioPermission = result
            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQ_AUDIO_PERM)
            return
        }
        try {
            val file = File(cacheDir, "baozaifan_rec_${System.currentTimeMillis()}.m4a")
            val r = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) MediaRecorder(this) else MediaRecorder()
            r.setAudioSource(MediaRecorder.AudioSource.MIC)
            r.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            r.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            r.setAudioEncodingBitRate(64000)
            r.setAudioSamplingRate(44100)
            r.setOutputFile(file.absolutePath)
            r.prepare()
            r.start()
            recorder = r
            recordFile = file
            recordStartedAt = System.currentTimeMillis()
            result.success(null)
        } catch (e: Exception) {
            recorder?.release()
            recorder = null
            result.error("record", e.message ?: "无法开始录音", null)
        }
    }

    private fun stopRecord(result: MethodChannel.Result) {
        val r = recorder
        recorder = null
        if (r == null) {
            result.error("record", "没有正在进行的录音", null)
            return
        }
        try {
            r.stop()
        } catch (_: Exception) {
        }
        try {
            r.release()
        } catch (_: Exception) {
        }
        val file = recordFile
        val ms = System.currentTimeMillis() - recordStartedAt
        recordFile = null
        if (file == null || !file.exists()) {
            result.error("record", "录音失败", null)
            return
        }
        result.success(mapOf("path" to file.absolutePath, "durationMs" to ms))
    }

    private fun playVoice(path: String?, result: MethodChannel.Result) {
        if (path == null || path.isEmpty()) {
            result.error("bad_args", "缺少语音文件路径", null)
            return
        }
        try {
            stopPlayer()
            val p = MediaPlayer()
            p.setDataSource(path)
            p.prepare()
            p.start()
            p.setOnCompletionListener {
                try {
                    it.release()
                } catch (_: Exception) {
                }
                if (player === it) player = null
            }
            player = p
            result.success(null)
        } catch (e: Exception) {
            result.error("play", e.message ?: "播放失败", null)
        }
    }

    private fun stopVoice(result: MethodChannel.Result) {
        stopPlayer()
        result.success(null)
    }

    private fun stopPlayer() {
        try {
            player?.stop()
        } catch (_: Exception) {
        }
        try {
            player?.release()
        } catch (_: Exception) {
        }
        player = null
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_AUDIO_PERM) {
            val res = pendingAudioPermission
            pendingAudioPermission = null
            if (res == null) return
            if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                startRecord(res)
            } else {
                res.error("permission", "需要麦克风权限才能录音", null)
            }
        } else if (requestCode == REQ_CALL_AUDIO_PERM) {
            val res = pendingCallAudioResult
            pendingCallAudioResult = null
            if (res == null) return
            if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                startCallAudio(res)
            } else {
                res.error("call_audio", "需要麦克风权限才能通话", null)
            }
        } else if (requestCode == REQ_CAMERA_PERM) {
            val res = pendingCameraResult
            pendingCameraResult = null
            if (res == null) return
            if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                startCallVideo(res)
            } else {
                res.error("camera", "需要相机权限才能视频通话", null)
            }
        } else if (requestCode == REQ_LOCATION_PERM) {
            val res = pendingLocationResult
            pendingLocationResult = null
            if (res == null) return
            val granted = grantResults.isNotEmpty() &&
                grantResults.any { it == PackageManager.PERMISSION_GRANTED }
            if (granted) {
                fetchLocation(res)
            } else {
                res.error("location", "需要定位权限才能发送位置", null)
            }
        }
    }

    // ---------- 音视频通话：音频 ----------

    private fun startCallAudio(result: MethodChannel.Result) {
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            pendingCallAudioResult = result
            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQ_CALL_AUDIO_PERM)
            return
        }
        try {
            stopCallAudioInternal()
            val minRec = AudioRecord.getMinBufferSize(
                16000, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT
            )
            val rec = AudioRecord(
                MediaRecorder.AudioSource.MIC,
                16000,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                maxOf(minRec, 6400)
            )
            val minTrack = AudioTrack.getMinBufferSize(
                16000, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT
            )
            val track = AudioTrack(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build(),
                AudioFormat.Builder()
                    .setSampleRate(16000)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build(),
                maxOf(minTrack, 6400),
                AudioTrack.MODE_STREAM,
                AudioManager.AUDIO_SESSION_ID_GENERATE
            )
            if (rec.state != AudioRecord.STATE_INITIALIZED || track.state != AudioTrack.STATE_INITIALIZED) {
                try { rec.release() } catch (_: Exception) {}
                try { track.release() } catch (_: Exception) {}
                result.error("call_audio", "音频设备不可用", null)
                return
            }
            callAudioRecord = rec
            callAudioTrack = track
            synchronized(callAudioLock) { callAudioReadQueue.clear() }
            callAudioWriteQueue.clear()
            callRecording = true
            rec.startRecording()
            track.play()
            callReadThread = Thread {
                val buf = ByteArray(640)
                while (callRecording) {
                    val n = try { rec.read(buf, 0, buf.size) } catch (_: Exception) { -1 }
                    if (n > 0) {
                        val chunk = buf.copyOf(n)
                        synchronized(callAudioLock) {
                            if (callAudioReadQueue.size >= 64) callAudioReadQueue.removeFirst()
                            callAudioReadQueue.addLast(chunk)
                        }
                    } else if (n < 0) {
                        try { Thread.sleep(10) } catch (_: InterruptedException) {}
                    }
                }
            }.also { it.isDaemon = true; it.start() }
            callWriteThread = Thread {
                while (callRecording) {
                    try {
                        val chunk = callAudioWriteQueue.poll(100, TimeUnit.MILLISECONDS)
                        if (chunk != null) track.write(chunk, 0, chunk.size)
                    } catch (_: Exception) {
                    }
                }
            }.also { it.isDaemon = true; it.start() }
            result.success(null)
        } catch (e: Exception) {
            stopCallAudioInternal()
            result.error("call_audio", e.message ?: "无法启动音频", null)
        }
    }

    private fun readCallAudio(result: MethodChannel.Result) {
        val out = ByteArrayOutputStream()
        synchronized(callAudioLock) {
            while (callAudioReadQueue.isNotEmpty()) out.write(callAudioReadQueue.removeFirst())
        }
        val bytes = out.toByteArray()
        result.success(if (bytes.isEmpty()) null else bytes)
    }

    private fun stopCallAudioInternal() {
        callRecording = false
        val rec = callAudioRecord
        val track = callAudioTrack
        callAudioRecord = null
        callAudioTrack = null
        if (rec != null) {
            try { rec.stop() } catch (_: Exception) {}
            try { rec.release() } catch (_: Exception) {}
        }
        if (track != null) {
            try { track.stop() } catch (_: Exception) {}
            try { track.release() } catch (_: Exception) {}
        }
        val rt = callReadThread
        val wt = callWriteThread
        callReadThread = null
        callWriteThread = null
        try { rt?.join(400) } catch (_: Exception) {}
        try { wt?.interrupt(); wt?.join(200) } catch (_: Exception) {}
        synchronized(callAudioLock) { callAudioReadQueue.clear() }
        callAudioWriteQueue.clear()
    }

    // ---------- 音视频通话：摄像头（Camera2） ----------

    private fun startCallVideo(result: MethodChannel.Result) {
        if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            pendingCameraResult = result
            requestPermissions(arrayOf(Manifest.permission.CAMERA), REQ_CAMERA_PERM)
            return
        }
        try {
            stopCallVideoInternal()
            val manager = getSystemService(CAMERA_SERVICE) as CameraManager
            var cameraId: String? = null
            for (id in manager.cameraIdList) {
                val c = manager.getCameraCharacteristics(id)
                val facing = c.get(CameraCharacteristics.LENS_FACING)
                if (cameraId == null || facing == CameraCharacteristics.LENS_FACING_FRONT) {
                    cameraId = id
                }
                if (facing == CameraCharacteristics.LENS_FACING_FRONT) break
            }
            if (cameraId == null) {
                result.error("camera", "没有可用的摄像头", null)
                return
            }
            val chars = manager.getCameraCharacteristics(cameraId)
            val map = chars.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
            val sizes = map?.getOutputSizes(ImageFormat.YUV_420_888)
            val size = sizes?.filter { it.width >= 160 && it.height >= 120 }
                ?.minByOrNull { kotlin.math.abs(it.width - 320) + kotlin.math.abs(it.height - 240) }
                ?: sizes?.firstOrNull()
            val w = size?.width ?: 320
            val h = size?.height ?: 240
            val thread = HandlerThread("baozaifan_camera").also { it.start() }
            val handler = Handler(thread.looper)
            val reader = ImageReader.newInstance(w, h, ImageFormat.YUV_420_888, 2)
            reader.setOnImageAvailableListener({ r ->
                val image = r.acquireLatestImage() ?: return@setOnImageAvailableListener
                try {
                    val jpeg = imageToJpeg(image)
                    if (jpeg != null && jpeg.isNotEmpty()) {
                        latestVideoFrame = jpeg
                        videoFrameSeq++
                    }
                } catch (_: Exception) {
                } finally {
                    try { image.close() } catch (_: Exception) {}
                }
            }, handler)
            cameraThread = thread
            cameraHandler = handler
            imageReader = reader
            lastReadVideoSeq = 0L
            videoFrameSeq = 0L
            latestVideoFrame = null
            cameraCapturing = true
            manager.openCamera(cameraId, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    if (!cameraCapturing) {
                        try { camera.close() } catch (_: Exception) {}
                        return
                    }
                    cameraDevice = camera
                    try {
                        @Suppress("DEPRECATION")
                        camera.createCaptureSession(
                            listOf(reader.surface),
                            object : CameraCaptureSession.StateCallback() {
                                override fun onConfigured(session: CameraCaptureSession) {
                                    cameraSession = session
                                    try {
                                        val req = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW)
                                        req.addTarget(reader.surface)
                                        session.setRepeatingRequest(req.build(), null, handler)
                                    } catch (_: Exception) {
                                    }
                                }
                                override fun onConfigureFailed(session: CameraCaptureSession) {}
                            },
                            handler
                        )
                    } catch (_: Exception) {
                    }
                }
                override fun onDisconnected(camera: CameraDevice) {
                    try { camera.close() } catch (_: Exception) {}
                }
                override fun onError(camera: CameraDevice, error: Int) {
                    try { camera.close() } catch (_: Exception) {}
                }
            }, handler)
            result.success(null)
        } catch (e: Exception) {
            stopCallVideoInternal()
            result.error("camera", e.message ?: "无法打开摄像头", null)
        }
    }

    private fun readCallVideoFrame(result: MethodChannel.Result) {
        val seq = videoFrameSeq
        if (seq == lastReadVideoSeq) {
            result.success(null)
            return
        }
        lastReadVideoSeq = seq
        result.success(latestVideoFrame)
    }

    private fun stopCallVideoInternal() {
        cameraCapturing = false
        try { cameraSession?.close() } catch (_: Exception) {}
        cameraSession = null
        try { cameraDevice?.close() } catch (_: Exception) {}
        cameraDevice = null
        try { imageReader?.close() } catch (_: Exception) {}
        imageReader = null
        val thread = cameraThread
        cameraThread = null
        cameraHandler = null
        try { thread?.quitSafely() } catch (_: Exception) {}
        latestVideoFrame = null
    }

    private fun imageToJpeg(image: Image): ByteArray? {
        val w = image.width
        val h = image.height
        if (w <= 0 || h <= 0) return null
        val yPlane = image.planes[0]
        val uPlane = image.planes[1]
        val vPlane = image.planes[2]
        val yBuf = yPlane.buffer
        val uBuf = uPlane.buffer
        val vBuf = vPlane.buffer
        val yRow = yPlane.rowStride
        val yPix = yPlane.pixelStride
        val uRow = uPlane.rowStride
        val uPix = uPlane.pixelStride
        val vRow = vPlane.rowStride
        val vPix = vPlane.pixelStride
        val nv21 = ByteArray(w * h * 3 / 2)
        var pos = 0
        for (row in 0 until h) {
            var idx = row * yRow
            for (col in 0 until w) {
                nv21[pos++] = yBuf.get(idx)
                idx += yPix
            }
        }
        val cw = w / 2
        val ch = h / 2
        for (row in 0 until ch) {
            var ui = row * uRow
            var vi = row * vRow
            for (col in 0 until cw) {
                nv21[pos++] = vBuf.get(vi)
                nv21[pos++] = uBuf.get(ui)
                vi += vPix
                ui += uPix
            }
        }
        val yuv = YuvImage(nv21, ImageFormat.NV21, w, h, null)
        val out = ByteArrayOutputStream()
        yuv.compressToJpeg(Rect(0, 0, w, h), 55, out)
        return out.toByteArray()
    }

    // ---------- 拍照方向修正 ----------

    private fun readPhotoWithOrientation(file: File): ByteArray {
        val bytes = file.readBytes()
        try {
            val exif = ExifInterface(file.absolutePath)
            val orientation = exif.getAttributeInt(
                ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL
            )
            if (orientation == ExifInterface.ORIENTATION_NORMAL ||
                orientation == ExifInterface.ORIENTATION_UNDEFINED
            ) {
                return bytes
            }
            val bmp = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return bytes
            val matrix = Matrix()
            when (orientation) {
                ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
                ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
                ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
                ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
                ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
                ExifInterface.ORIENTATION_TRANSPOSE -> {
                    matrix.postRotate(90f)
                    matrix.postScale(-1f, 1f)
                }
                ExifInterface.ORIENTATION_TRANSVERSE -> {
                    matrix.postRotate(270f)
                    matrix.postScale(-1f, 1f)
                }
            }
            var out = Bitmap.createBitmap(bmp, 0, 0, bmp.width, bmp.height, matrix, true)
            if (out !== bmp) bmp.recycle()
            val maxSide = maxOf(out.width, out.height)
            if (maxSide > 1600) {
                val scale = 1600f / maxSide
                val scaled = Bitmap.createScaledBitmap(
                    out, (out.width * scale).toInt(), (out.height * scale).toInt(), true
                )
                if (scaled !== out) out.recycle()
                out = scaled
            }
            val baos = ByteArrayOutputStream()
            out.compress(Bitmap.CompressFormat.JPEG, 90, baos)
            out.recycle()
            return baos.toByteArray()
        } catch (_: Exception) {
            return bytes
        }
    }

    // ---------- 定位 / 打开地图链接 ----------

    private fun openUrl(url: String?, result: MethodChannel.Result) {
        if (url.isNullOrEmpty()) {
            result.error("bad_args", "缺少链接", null)
            return
        }
        try {
            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
            result.success(null)
        } catch (e: Exception) {
            result.error("open", e.message ?: "无法打开链接", null)
        }
    }

    private fun getLocation(result: MethodChannel.Result) {
        val fine = checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        val coarse = checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
        if (!fine && !coarse) {
            pendingLocationResult = result
            requestPermissions(
                arrayOf(
                    Manifest.permission.ACCESS_FINE_LOCATION,
                    Manifest.permission.ACCESS_COARSE_LOCATION
                ),
                REQ_LOCATION_PERM
            )
            return
        }
        fetchLocation(result)
    }

    private fun fetchLocation(result: MethodChannel.Result) {
        Thread {
            try {
                val lm = getSystemService(LOCATION_SERVICE) as LocationManager
                var best: Location? = null
                val providers = try { lm.getProviders(true) } catch (_: Exception) { emptyList() }
                for (p in providers) {
                    try {
                        val l = lm.getLastKnownLocation(p)
                        val cur = best
                        if (l != null && (cur == null || l.time > cur.time)) best = l
                    } catch (_: Exception) {
                    }
                }
                // 上次定位不存在或超过 60 秒时，主动请求一次新的定位
                val cur = best
                if (cur == null || System.currentTimeMillis() - cur.time > 60000) {
                    val fresh = requestFreshLocation(lm)
                    if (fresh != null) best = fresh
                }
                val loc = best
                if (loc == null) {
                    mainHandler.post {
                        result.error("location", "无法获取当前位置，请确认手机已开启定位服务", null)
                    }
                    return@Thread
                }
                var name = "我的位置"
                var address = String.format(Locale.US, "%.5f, %.5f", loc.latitude, loc.longitude)
                try {
                    @Suppress("DEPRECATION")
                    val list = Geocoder(this, Locale.getDefault())
                        .getFromLocation(loc.latitude, loc.longitude, 1)
                    if (!list.isNullOrEmpty()) {
                        val a = list[0]
                        val n = a.featureName ?: a.thoroughfare ?: a.locality ?: a.subAdminArea
                        val ad = a.getAddressLine(0)
                        if (!n.isNullOrBlank() && n != "Unnamed Road") name = n
                        if (!ad.isNullOrBlank()) address = ad
                    }
                } catch (_: Exception) {
                }
                val map = mapOf(
                    "lat" to loc.latitude,
                    "lng" to loc.longitude,
                    "name" to name,
                    "address" to address
                )
                mainHandler.post { result.success(map) }
            } catch (e: Exception) {
                mainHandler.post { result.error("location", e.message ?: "定位失败", null) }
            }
        }.start()
    }

    private fun requestFreshLocation(lm: LocationManager): Location? {
        val latch = CountDownLatch(1)
        val holder = arrayOfNulls<Location>(1)
        val listener = object : LocationListener {
            override fun onLocationChanged(location: Location) {
                synchronized(holder) {
                    if (holder[0] == null) holder[0] = location
                }
                latch.countDown()
            }
            override fun onProviderEnabled(provider: String) {}
            override fun onProviderDisabled(provider: String) {}
            @Deprecated("Deprecated in Java")
            override fun onStatusChanged(provider: String?, status: Int, extras: android.os.Bundle?) {}
        }
        var requested = 0
        val candidates = try { lm.getProviders(true) } catch (_: Exception) { emptyList() }
        for (p in candidates) {
            if (p != LocationManager.GPS_PROVIDER && p != LocationManager.NETWORK_PROVIDER) continue
            try {
                @Suppress("DEPRECATION")
                lm.requestSingleUpdate(p, listener, Looper.getMainLooper())
                requested++
            } catch (_: Exception) {
            }
        }
        if (requested == 0) return null
        try {
            latch.await(8, TimeUnit.SECONDS)
        } catch (_: InterruptedException) {
        }
        try {
            lm.removeUpdates(listener)
        } catch (_: Exception) {
        }
        return synchronized(holder) { holder[0] }
    }

    // ---------- 本地通知 ----------

    private fun showNotification(title: String, body: String, result: MethodChannel.Result) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
            ) {
                requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQ_NOTIFY_PERM)
            }
            val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val channel = NotificationChannel(
                    CHANNEL_ID, "新消息", NotificationManager.IMPORTANCE_HIGH
                )
                channel.description = "煲仔饭新消息提醒"
                nm.createNotificationChannel(channel)
                Notification.Builder(this, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(this)
            }
            val intent = Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val piFlags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
            val pi = PendingIntent.getActivity(this, 0, intent, piFlags)
            @Suppress("DEPRECATION")
            builder.setSmallIcon(android.R.drawable.stat_notify_chat)
                .setContentTitle(title)
                .setContentText(body)
                .setContentIntent(pi)
                .setAutoCancel(true)
            nm.notify((System.currentTimeMillis() % 100000).toInt(), builder.build())
            result.success(null)
        } catch (e: Exception) {
            result.error("notify", e.message ?: "通知失败", null)
        }
    }

    companion object {
        private const val REQ_PICK = 4101
        private const val REQ_AUDIO_PERM = 4102
        private const val REQ_NOTIFY_PERM = 4103
        private const val REQ_CALL_AUDIO_PERM = 4104
        private const val REQ_CAMERA_PERM = 4105
        private const val REQ_LOCATION_PERM = 4106
        private const val MAX_FILE_BYTES = 20 * 1024 * 1024
        private const val CHANNEL_ID = "baozaifan_msgs"
    }
}
