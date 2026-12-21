package com.raisecaterror.meowdisplay.android.receiver

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import com.raisecaterror.meowdisplay.android.session.SessionHost
import com.raisecaterror.meowdisplay.core.session.DisplayMode

/**
 * The Mac has reported no usable physical display (asleep, waking, closed lid, headless): offer Extend (pv 17
 * `mirrorUnavailable`). Switching goes through the ordinary Mac-confirmed mode request.
 */
@Composable
fun MirrorUnavailableOffer(media: SessionHost) {
    val stream by media.session.streamSettings.collectAsState()
    val ui by media.ui.collectAsState()
    // Wait puts aside this offer, not the next one (another session, or the display went again).
    var dismissed by remember(ui.peerID, stream.mirrorUnavailable) { mutableStateOf(false) }
    if (!stream.mirrorUnavailable || !ui.admitted || dismissed) return
    AlertDialog(
        onDismissRequest = { dismissed = true },
        title = { Text("Mirror isn't available yet") },
        // Says only what the Mac reported (#255): it can be asleep, waking or switched off.
        text = { Text("Your Mac hasn't reported a usable display. You can wait for it to become available or use Extend.") },
        confirmButton = { TextButton(onClick = { media.session.requestDisplayMode(DisplayMode.Extend) }) { Text("Use Extend") } },
        dismissButton = { TextButton(onClick = { dismissed = true }) { Text("Wait") } },
    )
}

/** Mirror was asked for while already extending: the Mac stayed on Extend; this only explains (iOS). */
@Composable
fun MirrorRejectedNotice(media: SessionHost) {
    val stream by media.session.streamSettings.collectAsState()
    if (!stream.mirrorRejectedWhileExtending) return
    AlertDialog(
        onDismissRequest = { media.session.dismissMirrorRejection() },
        title = { Text("Mirror isn't available") },
        text = { Text("Mirror needs an active physical display on your Mac.") },
        confirmButton = { TextButton(onClick = { media.session.dismissMirrorRejection() }) { Text("OK") } },
    )
}

/**
 * The Mac said this app is too old to work with it (`updateRequired`, iOS `UpdateRequiredView`):
 * a full-screen notice whose main action gets the update. Unlike iOS it can be put aside, because
 * another Mac may still work with this version; Home keeps the notice until a new connection.
 */
@Composable
fun UpdateRequiredNotice(media: SessionHost) {
    val ui by media.ui.collectAsState()
    // A new notice (another Mac, or the same one again) shows again.
    var dismissed by remember(ui.peerID, ui.receiverUpdateRequired) { mutableStateOf(false) }
    val context = LocalContext.current
    if (!ui.receiverUpdateRequired || dismissed) return
    // The Mac's message arrives before it is authenticated, so its store URL is never opened:
    // the button always goes to this app's own Google Play listing (iOS uses its own App Store link).
    val link = "https://play.google.com/store/apps/details?id=${context.packageName}"
    Dialog(onDismissRequest = { dismissed = true }, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        BackHandler { dismissed = true }
        Surface(Modifier.fillMaxSize().semantics { paneTitle = "Update required" }, color = MaterialTheme.colorScheme.surface) {
            Column(
                Modifier.safeDrawingPadding().padding(32.dp),
                verticalArrangement = Arrangement.spacedBy(20.dp, Alignment.CenterVertically),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text("⬆", style = MaterialTheme.typography.displayMedium, color = MaterialTheme.colorScheme.primary, modifier = Modifier.clearAndSetSemantics {})
                Text("Update required", style = MaterialTheme.typography.headlineSmall, modifier = Modifier.semantics { heading() })
                Text(
                    ui.updateMessage ?: "Update MeowDisplay to keep using your second display.",
                    style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center,
                )
                Button(onClick = {
                    try {
                        context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(link)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    } catch (_: ActivityNotFoundException) {
                    }
                }, modifier = Modifier.fillMaxWidth()) { Text("Update on Google Play") }
                TextButton(onClick = { dismissed = true }) { Text("Not Now") }
            }
        }
    }
}
