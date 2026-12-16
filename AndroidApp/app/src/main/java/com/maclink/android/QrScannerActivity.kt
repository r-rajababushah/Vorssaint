package com.maclink.android

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.widget.ImageButton
import androidx.appcompat.app.AppCompatActivity
import com.journeyapps.barcodescanner.BarcodeCallback
import com.journeyapps.barcodescanner.BarcodeResult
import com.journeyapps.barcodescanner.DecoratedBarcodeView

class QrScannerActivity : AppCompatActivity() {

    private lateinit var barcodeView: DecoratedBarcodeView
    private var torchOn = false
    private var handled = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_qr_scanner)

        barcodeView = findViewById(R.id.barcodeScannerView)
        barcodeView.setStatusText("")

        findViewById<ImageButton>(R.id.btnCloseScanner).setOnClickListener {
            setResult(Activity.RESULT_CANCELED)
            finish()
        }

        val btnTorch = findViewById<ImageButton>(R.id.btnToggleTorch)
        btnTorch.setOnClickListener {
            torchOn = !torchOn
            if (torchOn) {
                barcodeView.setTorchOn()
            } else {
                barcodeView.setTorchOff()
            }
        }

        barcodeView.decodeContinuous(object : BarcodeCallback {
            override fun barcodeResult(result: BarcodeResult?) {
                val text = result?.text ?: return
                if (handled || text.isEmpty()) return
                handled = true
                val data = Intent().putExtra("qr_text", text)
                setResult(Activity.RESULT_OK, data)
                finish()
            }
        })
    }

    override fun onResume() {
        super.onResume()
        barcodeView.resume()
    }

    override fun onPause() {
        super.onPause()
        barcodeView.pause()
    }
}
