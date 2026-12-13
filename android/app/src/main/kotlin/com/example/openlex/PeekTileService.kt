package com.example.openlex

import android.content.Intent
import android.os.Build
import android.service.quicksettings.TileService
import androidx.annotation.RequiresApi

@RequiresApi(Build.VERSION_CODES.N)
class PeekTileService : TileService() {
    override fun onClick() {
        super.onClick()
        val intent = Intent(this, PeekActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            putExtra("from_clipboard", true)
        }
        startActivityAndCollapse(intent)
    }
}
