package com.example.kazumi

import androidx.core.content.FileProvider

/**
 * Dedicated FileProvider for in-app APK updates so its authority and path
 * configuration never collide with third-party plugin FileProviders.
 */
class UpdateFileProvider : FileProvider()
