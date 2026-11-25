package com.hoptodesk.app

import ffi.FFI

import android.Manifest
import android.content.Context
import android.media.*
import android.content.pm.PackageManager
import android.media.projection.MediaProjection
import androidx.annotation.RequiresApi
import androidx.core.app.ActivityCompat
import android.os.Build
import android.util.Log
import kotlin.concurrent.thread

const val AUDIO_ENCODING = AudioFormat.ENCODING_PCM_FLOAT //  ENCODING_OPUS need API 30
const val AUDIO_SAMPLE_RATE = 48000
const val AUDIO_CHANNEL_MASK = AudioFormat.CHANNEL_IN_STEREO

class AudioRecordHandle(private var context: Context, private var isVideoStart: ()->Boolean) {
    private val logTag = "LOG_AUDIO_RECORD_HANDLE"

    private var audioRecorder: AudioRecord? = null
    @Volatile
    private var audioRecordStat = false
    private var audioThread: Thread? = null
    var viewerInCall = false
        private set
    private val hostCallIds = mutableSetOf<Int>()

	@RequiresApi(Build.VERSION_CODES.M)
	private fun createAudioRecorder(inVoiceCall: Boolean, mediaProjection: MediaProjection?): AudioRecord? {
		if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
			return null
		}
		if (ActivityCompat.checkSelfPermission(
			context,
			Manifest.permission.RECORD_AUDIO
		) != PackageManager.PERMISSION_GRANTED
		) {
			Log.d(logTag, "createAudioRecorder failed, no RECORD_AUDIO permission")
			return null
		}

		var builder = AudioRecord.Builder()
		.setAudioFormat(
			AudioFormat.Builder()
				.setEncoding(AUDIO_ENCODING)
				.setSampleRate(AUDIO_SAMPLE_RATE)
				.setChannelMask(AUDIO_CHANNEL_MASK).build()
		);
		
		if (inVoiceCall) {
			builder.setAudioSource(MediaRecorder.AudioSource.VOICE_COMMUNICATION)
		} else {
			mediaProjection?.let {
				try {
					var apcc = AudioPlaybackCaptureConfiguration.Builder(it)
					.addMatchingUsage(AudioAttributes.USAGE_MEDIA)
					.addMatchingUsage(AudioAttributes.USAGE_ALARM)
					.addMatchingUsage(AudioAttributes.USAGE_GAME)
					.addMatchingUsage(AudioAttributes.USAGE_UNKNOWN).build();
					builder.setAudioPlaybackCaptureConfig(apcc);
				} catch (e: UnsupportedOperationException) {
					Log.w(logTag, "AudioPlaybackCaptureConfiguration unsupported, not capturing audio: ${e.message}")
					return null
				}
			} ?: let {
				Log.d(logTag, "createAudioRecorder failed, mediaProjection null")
				return null
			}
		}
		
		try {
			val recorder = builder.build()
			Log.d(logTag, "createAudioRecorder done")
			return recorder
		} catch (e: Exception) {
			Log.e(logTag, "Failed to create AudioRecord: ${e.message}")
			return null
		}
	}

    @RequiresApi(Build.VERSION_CODES.M)
    private fun createAudioReader(): AudioReader? {
        // read f32 to byte , length * 4
        val bufferSize = 2 * 4 * AudioRecord.getMinBufferSize(
            AUDIO_SAMPLE_RATE,
            AUDIO_CHANNEL_MASK,
            AUDIO_ENCODING
        )
        if (bufferSize <= 0) {
            Log.d(logTag, "get min buffer size fail!")
            return null
        }
        Log.d(logTag, "init audioData len:$bufferSize")
        return AudioReader(bufferSize, 4)
    }

    @RequiresApi(Build.VERSION_CODES.M)
    private fun startAudioRecorder(): Boolean {
        val recorder = audioRecorder ?: return false
        try {
            val reader = createAudioReader() ?: throw IllegalStateException("No audio buffer size")
            recorder.startRecording()
            if (recorder.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
                throw IllegalStateException("AudioRecord is not recording")
            }
            FFI.setFrameRawEnable("audio", true)
            audioRecordStat = true
            audioThread = thread {
                while (audioRecordStat) {
                    reader.readSync(recorder)?.let {
                        FFI.onAudioFrameUpdate(it)
                    }
                }
                Log.d(logTag, "Exit audio thread")
            }
            return true
        } catch (e: Exception) {
            Log.d(logTag, "startAudioRecorder fail:$e")
            stopAudioRecorder()
        }
        return false
    }

    private fun stopAudioRecorder() {
        audioRecordStat = false
        audioThread?.let {
            try {
                audioRecorder?.stop()
            } catch (e: IllegalStateException) {
                Log.w(logTag, "AudioRecord stop failed: ${e.message}")
            }
            it.join()
            FFI.setFrameRawEnable("audio", false)
        }
        audioThread = null
        audioRecorder?.release()
        audioRecorder = null
    }

    @RequiresApi(Build.VERSION_CODES.M)
    private fun restartAudioRecorder(inVoiceCall: Boolean, mediaProjection: MediaProjection?): Boolean {
        stopAudioRecorder()
        audioRecorder = createAudioRecorder(inVoiceCall, mediaProjection)
        return startAudioRecorder()
    }

    private fun inVoiceCall(): Boolean {
        return viewerInCall || hostCallIds.isNotEmpty()
    }

    private fun isVoiceCallActive(): Boolean {
        return audioRecorder?.audioSource == MediaRecorder.AudioSource.VOICE_COMMUNICATION
    }

    @RequiresApi(Build.VERSION_CODES.M)
    private fun ensureVoiceCapture(mediaProjection: MediaProjection?): Boolean {
        return isVoiceCallActive() || restartAudioRecorder(true, mediaProjection)
    }

    @RequiresApi(Build.VERSION_CODES.M)
    private fun leaveVoiceCapture(mediaProjection: MediaProjection?): Boolean {
        if (inVoiceCall()) {
            return true
        }
        if (isVideoStart()) {
            val micWasRecording = isVoiceCallActive()
            return restartAudioRecorder(false, mediaProjection) || !micWasRecording
        }
        stopAudioRecorder()
        return true
    }

    @Synchronized
    @RequiresApi(Build.VERSION_CODES.M)
    fun startPlaybackCapture(mediaProjection: MediaProjection?): Boolean {
        if (inVoiceCall()) {
            return ensureVoiceCapture(mediaProjection)
        }
        return restartAudioRecorder(false, mediaProjection)
    }

    private fun isSupportVoiceCall(): Boolean {
        return Build.VERSION.SDK_INT >= Build.VERSION_CODES.M
    }

    @Synchronized
    fun onVoiceCallStarted(mediaProjection: MediaProjection?): Boolean {
        if (!isSupportVoiceCall()) {
            return false
        }
        // No need to check if video or audio is started here.
        viewerInCall = true
        return ensureVoiceCapture(mediaProjection)
    }

    @Synchronized
    fun onVoiceCallClosed(mediaProjection: MediaProjection?): Boolean {
        // Return true if not supported, because is was not started.
        if (!isSupportVoiceCall() || !viewerInCall) {
            return true
        }
        viewerInCall = false
        return leaveVoiceCapture(mediaProjection)
    }

    @Synchronized
    @RequiresApi(Build.VERSION_CODES.M)
    fun startHostVoiceCall(connId: Int, mediaProjection: MediaProjection?): Boolean {
        hostCallIds.add(connId)
        return ensureVoiceCapture(mediaProjection)
    }

    @Synchronized
    @RequiresApi(Build.VERSION_CODES.M)
    fun endHostVoiceCall(connId: Int, mediaProjection: MediaProjection?): Boolean {
        if (!hostCallIds.remove(connId)) {
            return true
        }
        return leaveVoiceCapture(mediaProjection)
    }

    @Synchronized
    fun endAllHostVoiceCalls() {
        hostCallIds.clear()
        tryReleaseAudio()
    }

    @Synchronized
    fun tryReleaseAudio() {
        if (inVoiceCall() || isVideoStart()) {
            return
        }
        stopAudioRecorder()
    }

    @Synchronized
    fun destroy() {
        Log.d(logTag, "destroy audio record handle")

        viewerInCall = false
        hostCallIds.clear()
        stopAudioRecorder()
    }
}
