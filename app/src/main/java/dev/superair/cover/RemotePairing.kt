package dev.superair.cover

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.common.BitMatrix
import com.google.zxing.qrcode.QRCodeWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import dev.superair.glasses.Home
import dev.superair.hud.HudTheme
import dev.superair.remote.RemoteServer
import kotlinx.coroutines.delay

/**
 * Settings → iPhone remote: the QR code SuperAir Remote on the iPhone scans to pair.
 *
 * It holds this phone's id, its Wi-Fi address and the secret key, so it is shown only here, on
 * the cover in your hand, and never on the glasses. NEW CODE replaces the key, which cuts off the
 * iPhone paired with the old one.
 */
@Composable
fun RemotePairing(modifier: Modifier = Modifier) {
    var version by remember { mutableIntStateOf(0) }
    var link by remember { mutableStateOf(RemoteServer.pairingLink()) }
    // The address can change under the screen (another Wi-Fi), so the code follows it.
    LaunchedEffect(version) {
        while (true) { link = RemoteServer.pairingLink(); delay(2000) }
    }
    val matrix = remember(link) { qr(link) }
    val peer = RemoteServer.peer
    val address = RemoteServer.wifiAddress()

    Column(modifier.padding(top = 6.dp).clip(RoundedCornerShape(18.dp)).background(Color.White.copy(alpha = 0.08f))
        .padding(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            // Dark modules on white, with a quiet margin: what a camera needs to read it.
            Box(Modifier.size(196.dp).clip(RoundedCornerShape(12.dp)).background(Color.White).padding(10.dp)) {
                matrix?.let { QrCode(it, Modifier.size(176.dp)) }
            }
            Column(Modifier.height(196.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                BasicText("IPHONE REMOTE", style = HudTheme.mont(12f, tracking = 2f))
                BasicText(when {
                    peer != null -> "$peer is connected."
                    address == null -> "Join a Wi-Fi network: the iPhone finds this phone on it."
                    else -> "Open SuperAir Remote on the iPhone and scan this. Both phones need the same Wi-Fi."
                }, style = HudTheme.mont(11f, FontWeight.SemiBold, color = if (peer != null) HudTheme.accent else HudTheme.inkDim))
                Box(Modifier.weight(1f))
                Pill("NEW CODE") { RemoteServer.newCode(); version++ }
                Pill("DONE") { Home.pairingOpen = false }
            }
        }
    }
}

@Composable
private fun Pill(label: String, action: () -> Unit) {
    Box(Modifier.fillMaxWidth().height(40.dp).clip(RoundedCornerShape(20.dp))
        .background(Color.White.copy(alpha = 0.14f)).clickable { action() }, contentAlignment = Alignment.Center) {
        BasicText(label, style = HudTheme.mont(11f, tracking = 1.5f, color = HudTheme.accent))
    }
}

@Composable
private fun QrCode(matrix: BitMatrix, modifier: Modifier) {
    Canvas(modifier) {
        val cell = size.minDimension / matrix.width
        for (y in 0 until matrix.height) for (x in 0 until matrix.width) {
            if (matrix[x, y]) drawRect(Color.Black, Offset(x * cell, y * cell), Size(cell + 0.5f, cell + 0.5f))
        }
    }
}

private fun qr(text: String): BitMatrix? = runCatching {
    QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 0, 0,
        mapOf(EncodeHintType.MARGIN to 0, EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.M))
}.getOrNull()
