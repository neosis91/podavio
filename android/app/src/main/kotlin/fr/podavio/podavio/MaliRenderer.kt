package fr.podavio.podavio

import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.GLES20
import android.util.Log

/**
 * Le pilote Mali (Pixel 6 à 9, Tensor) se tue dans son fil
 * `mali-event-hand` pendant Impeller Vulkan : SIGSEGV à l’adresse 0 dans
 * `libGLES_mali.so` (`basep_cpu_queue_process`). Skia n’ouvre pas cette file.
 */
internal object MaliRenderer {
    private const val TAG = "MaliRenderer"

    @Volatile private var cached: Boolean? = null

    fun disablesImpeller(): Boolean {
        cached?.let { return it }
        val disable = probe()
        cached = disable
        return disable
    }

    private fun probe(): Boolean {
        return try {
            val renderer = glesRenderer()
            Log.i(TAG, "GPU ${renderer ?: "inconnu"}")
            crashesOn(renderer)
        } catch (error: Throwable) {
            Log.w(TAG, "Lecture du GPU impossible", error)
            false
        }
    }

    internal fun crashesOn(renderer: String?): Boolean {
        if (renderer == null) return false
        val name = renderer.lowercase()
        return name.contains("mali") || name.contains("immortalis")
    }

    private fun glesRenderer(): String? {
        val display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        if (display == EGL14.EGL_NO_DISPLAY) return null
        val version = IntArray(2)
        if (!EGL14.eglInitialize(display, version, 0, version, 1)) return null
        try {
            val attribs = intArrayOf(
                EGL14.EGL_RENDERABLE_TYPE,
                EGL14.EGL_OPENGL_ES2_BIT,
                EGL14.EGL_NONE,
            )
            val configs = arrayOfNulls<EGLConfig>(1)
            val count = IntArray(1)
            if (!EGL14.eglChooseConfig(
                    display,
                    attribs,
                    0,
                    configs,
                    0,
                    1,
                    count,
                    0,
                ) || count[0] == 0
            ) {
                return null
            }
            val config = configs[0] ?: return null
            val contextAttribs = intArrayOf(
                EGL14.EGL_CONTEXT_CLIENT_VERSION,
                2,
                EGL14.EGL_NONE,
            )
            val context = EGL14.eglCreateContext(
                display,
                config,
                EGL14.EGL_NO_CONTEXT,
                contextAttribs,
                0,
            )
            if (context == EGL14.EGL_NO_CONTEXT) return null
            val surfaceAttribs = intArrayOf(
                EGL14.EGL_WIDTH,
                1,
                EGL14.EGL_HEIGHT,
                1,
                EGL14.EGL_NONE,
            )
            val surface = EGL14.eglCreatePbufferSurface(display, config, surfaceAttribs, 0)
            if (surface == EGL14.EGL_NO_SURFACE) {
                EGL14.eglDestroyContext(display, context)
                return null
            }
            try {
                if (!EGL14.eglMakeCurrent(display, surface, surface, context)) return null
                return GLES20.glGetString(GLES20.GL_RENDERER)
            } finally {
                EGL14.eglMakeCurrent(
                    display,
                    EGL14.EGL_NO_SURFACE,
                    EGL14.EGL_NO_SURFACE,
                    EGL14.EGL_NO_CONTEXT,
                )
                EGL14.eglDestroySurface(display, surface)
                EGL14.eglDestroyContext(display, context)
            }
        } finally {
            EGL14.eglTerminate(display)
        }
    }
}
