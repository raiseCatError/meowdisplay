package com.raisecaterror.meowdisplay.android.receiver

import android.content.Context
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** The license texts this app carries in its assets (app/build.gradle.kts, ThirdPartyNotices). */
internal enum class LicenseDocument(val title: String, val asset: String) {
    App("MeowDisplay", "LICENSE"),
    ThirdParty("Third-Party Software", "ThirdPartyNotices.txt"),
}

/** The text in pieces small enough to lay out lazily, split at blank lines. */
internal fun licenseParagraphs(text: String): List<String> =
    text.split("\n\n").map { it.trim('\n') }.filter { it.isNotBlank() }

@Composable
internal fun LicensesDialog(onDismiss: () -> Unit) {
    var document by remember { mutableStateOf(LicenseDocument.App) }
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize()) {
            Column {
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("Licenses", style = MaterialTheme.typography.titleLarge, modifier = Modifier.semantics { heading() })
                    Spacer(Modifier.weight(1f))
                    TextButton(onClick = onDismiss) { Text("Done") }
                }
                Row(Modifier.padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    LicenseDocument.entries.forEach { entry ->
                        FilterChip(selected = entry == document, onClick = { document = entry }, label = { Text(entry.title) })
                    }
                }
                // Keyed, so each text opens at its top.
                key(document) { LicenseText(document) }
            }
        }
    }
}

@Composable
private fun LicenseText(document: LicenseDocument) {
    val context = LocalContext.current
    val paragraphs by produceState(emptyList<String>(), document) {
        value = withContext(Dispatchers.IO) { licenseParagraphs(readAsset(context, document.asset)) }
    }
    LazyColumn(contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        items(paragraphs) { Text(it, style = MaterialTheme.typography.bodySmall) }
    }
}

private fun readAsset(context: Context, name: String): String =
    runCatching { context.assets.open(name).bufferedReader().use { it.readText() } }.getOrDefault("")
