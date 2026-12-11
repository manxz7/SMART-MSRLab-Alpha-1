@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.smart.msrlab.ui.components

// ============================================================
// ProductPicker.kt — MODULE DIKONGSI: "Produk mana yang anda lihat?"
// ============================================================
// Sepadan dengan flutter/lib/widgets/product_picker_sheet.dart.
// Digunakan oleh Scan Product (ScannerScreen) dan Live Scan Rak (LiveScanScreen).
//
// Aliran:
//   1. AI baca nama (cth. "Lipton Ekstra Kaw")
//   2. Sheet ini → senarai produk JAKIM dari brand yang sepadan (/candidates)
//   3. Pengguna pilih → /scan-feedback → app "belajar"
//   4. Halaman status halal untuk produk yang dipilih
//
// Prinsip: app TIDAK melabel HALAL berdasarkan tekaan AI. Pengguna yang mengesahkan.
// ============================================================

import android.content.Context
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.smart.msrlab.SmartApplication
import com.smart.msrlab.data.model.HalalProduct
import com.smart.msrlab.data.model.ProductCandidate
import com.smart.msrlab.data.model.ShelfItem
import com.smart.msrlab.data.remote.RetrofitClient
import kotlinx.coroutines.launch
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.MultipartBody
import okhttp3.RequestBody.Companion.toRequestBody
import java.security.SecureRandom

private val Green = Color(0xFF1B7A4B)

// ─────────────────────────────────────────────────────────────────────────────
// Panggilan server
// ─────────────────────────────────────────────────────────────────────────────
object ProductMatchRepo {
    private fun api() = RetrofitClient.create(SmartApplication.prefs.getApiUrlBlocking())

    /** ID rawak peranti (bukan maklumat peribadi) untuk mengenal pasti undi berulang. */
    fun deviceId(context: Context): String {
        val sp = context.getSharedPreferences("smart_match", Context.MODE_PRIVATE)
        sp.getString("device_id", null)?.let { return it }
        val bytes = ByteArray(16).also { SecureRandom().nextBytes(it) }
        val id = bytes.joinToString("") { "%02x".format(it) }
        sp.edit().putString("device_id", id).apply()
        return id
    }

    suspend fun candidates(brand: String, product: String) = api().candidates(brand, product)

    suspend fun sendFeedback(
        context: Context,
        readBrand: String,
        readProduct: String,
        chosenProductId: Int?,
        notInList: Boolean,
        source: String,           // "scan_product" | "live_scan"
        image: ByteArray?,
    ) = api().scanFeedback(buildList {
        add(MultipartBody.Part.createFormData("read_brand", readBrand))
        add(MultipartBody.Part.createFormData("read_product", readProduct))
        add(MultipartBody.Part.createFormData("not_in_list", notInList.toString()))
        add(MultipartBody.Part.createFormData("source", source))
        add(MultipartBody.Part.createFormData("device_id", deviceId(context)))
        if (chosenProductId != null && !notInList) {
            add(MultipartBody.Part.createFormData("chosen_product_id", chosenProductId.toString()))
        }
        if (image != null) {
            add(MultipartBody.Part.createFormData(
                "file", "crop.jpg", image.toRequestBody("image/jpeg".toMediaType())))
        }
    })

    /** Baca nama sehingga 12 crop sekaligus (Live Scan Rak). */
    suspend fun identifyShelf(crops: List<ByteArray>): List<ShelfItem> {
        if (crops.isEmpty()) return emptyList()
        val parts = crops.take(12).mapIndexed { i, bytes ->
            MultipartBody.Part.createFormData(
                "files", "crop$i.jpg", bytes.toRequestBody("image/jpeg".toMediaType()))
        }
        return api().identifyShelf(parts).items
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// State: satu tempat untuk membuka sheet + halaman status dari mana-mana skrin
// ─────────────────────────────────────────────────────────────────────────────
data class PickerRequest(
    val brand: String,
    val product: String,
    val source: String,
    val image: ByteArray? = null,
    val initial: List<ProductCandidate>? = null,
    val brandFound: Boolean? = null,
)

data class StatusRequest(val product: HalalProduct, val votes: Int, val caution: Boolean)

class PickerState {
    var picker by mutableStateOf<PickerRequest?>(null)
    var status by mutableStateOf<StatusRequest?>(null)
    var notInListShown by mutableStateOf(false)

    fun open(req: PickerRequest) { picker = req }
    fun showStatus(product: HalalProduct, votes: Int, caution: Boolean = false) {
        status = StatusRequest(product, votes, caution)
    }
}

@Composable
fun rememberPickerState() = remember { PickerState() }

/** Letakkan SEKALI dalam skrin yang menggunakan module ini. */
@Composable
fun ProductPickerHost(state: PickerState) {
    state.picker?.let { req ->
        ProductPickerSheet(req, onDismiss = { state.picker = null }, onChosen = { c, votes ->
            state.picker = null
            state.showStatus(c.toHalalProduct(), votes, c.needsCaution)
        }, onNotInList = {
            state.picker = null
            state.notInListShown = true
        })
    }
    state.status?.let { s ->
        HalalStatusDialog(s, onDismiss = { state.status = null })
    }
    if (state.notInListShown) {
        AlertDialog(
            onDismissRequest = { state.notInListShown = false },
            icon = { Icon(Icons.Default.Info, null, tint = Color(0xFFE65100)) },
            title = { Text("Terima kasih") },
            text = {
                Text("Maklum balas anda direkodkan dan membantu SMART menjadi lebih tepat.\n\n" +
                    "Produk ini tidak dapat disahkan dari direktori JAKIM. Ini tidak semestinya " +
                    "bermaksud tidak halal — semak logo halal pada pembungkusan (Scan Logo Halal).")
            },
            confirmButton = { TextButton(onClick = { state.notInListShown = false }) { Text("OK") } },
        )
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Sheet "Produk mana yang anda lihat?"
// ─────────────────────────────────────────────────────────────────────────────
@Composable
private fun ProductPickerSheet(
    req: PickerRequest,
    onDismiss: () -> Unit,
    onChosen: (ProductCandidate, Int) -> Unit,
    onNotInList: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var candidates by remember { mutableStateOf(req.initial ?: emptyList()) }
    var brandFound by remember { mutableStateOf(req.brandFound ?: req.initial?.isNotEmpty() ?: false) }
    var loading by remember { mutableStateOf(req.initial == null) }
    var error by remember { mutableStateOf<String?>(null) }
    var selected by remember { mutableStateOf<ProductCandidate?>(null) }
    var sending by remember { mutableStateOf(false) }
    var filter by remember { mutableStateOf("") }

    fun load() {
        loading = true; error = null
        scope.launch {
            try {
                val r = ProductMatchRepo.candidates(req.brand, req.product)
                candidates = r.candidates; brandFound = r.brandFound
            } catch (e: Exception) {
                error = "Gagal dapatkan senarai produk: ${e.message}"
            }
            loading = false
        }
    }
    LaunchedEffect(req) { if (req.initial == null) load() }

    fun feedback(chosen: ProductCandidate?, after: (Int) -> Unit) {
        sending = true
        scope.launch {
            val votes = try {
                ProductMatchRepo.sendFeedback(
                    context, req.brand, req.product, chosen?.id, chosen == null, req.source, req.image,
                ).votes
            } catch (_: Exception) {
                (chosen?.votes ?: 0) + 1 // gagal simpan tidak menghalang pengguna melihat status
            }
            sending = false
            after(votes)
        }
    }

    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
            Text("Produk mana yang anda lihat?", fontSize = 18.sp, fontWeight = FontWeight.Bold)
            Spacer(Modifier.height(4.dp))
            Text("AI membaca: ${"${req.brand} ${req.product}".trim()}", fontWeight = FontWeight.Medium)
            Text("Pilihan anda membantu SMART mengenal produk ini dengan lebih tepat.",
                fontSize = 12.sp, color = Color.Gray)
            if (candidates.size > 6) {
                Spacer(Modifier.height(8.dp))
                OutlinedTextField(
                    value = filter, onValueChange = { filter = it }, singleLine = true,
                    leadingIcon = { Icon(Icons.Default.Search, null) },
                    placeholder = { Text("Tapis senarai…") }, modifier = Modifier.fillMaxWidth(),
                )
            }
            HorizontalDivider(Modifier.padding(vertical = 8.dp))

            val visible = if (filter.isBlank()) candidates else candidates.filter {
                "${it.productName} ${it.company} ${it.brand}".contains(filter, ignoreCase = true)
            }
            Box(Modifier.fillMaxWidth().heightIn(min = 160.dp, max = 460.dp)) {
                when {
                    loading -> CircularProgressIndicator(Modifier.align(Alignment.Center))
                    error != null -> Column(Modifier.align(Alignment.Center), horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(error!!, color = Color.Red, textAlign = TextAlign.Center)
                        OutlinedButton(onClick = { load() }) { Text("Cuba lagi") }
                    }
                    candidates.isEmpty() -> Column(
                        Modifier.align(Alignment.Center).padding(16.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Icon(Icons.Default.SearchOff, null, tint = Color.LightGray, modifier = Modifier.size(52.dp))
                        Text("Brand \"${req.brand}\" tidak dijumpai dalam direktori halal JAKIM.",
                            fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
                        Text("Produk import mungkin disahkan oleh badan halal luar negara. " +
                            "Semak logo halal pada pembungkusan dengan \"Scan Logo Halal\".",
                            fontSize = 13.sp, color = Color.Gray, textAlign = TextAlign.Center)
                    }
                    else -> LazyColumn(Modifier.fillMaxWidth()) {
                        if (!brandFound || visible.any { it.needsCaution }) item { CautionBanner() }
                        items(visible, key = { it.id }) { c ->
                            CandidateRow(c, selected?.id == c.id) { selected = c }
                        }
                    }
                }
            }

            Row(Modifier.fillMaxWidth().padding(vertical = 12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedButton(
                    onClick = { feedback(null) { onNotInList() } },
                    enabled = !sending && !loading, modifier = Modifier.weight(1f),
                ) { Text("Tiada dalam senarai") }
                Button(
                    onClick = { selected?.let { c -> feedback(c) { v -> onChosen(c, v) } } },
                    enabled = selected != null && !sending, modifier = Modifier.weight(1f),
                    colors = ButtonDefaults.buttonColors(containerColor = Green),
                ) {
                    if (sending) CircularProgressIndicator(Modifier.size(18.dp), color = Color.White, strokeWidth = 2.dp)
                    else Text("Sahkan pilihan")
                }
            }
            Spacer(Modifier.navigationBarsPadding())
        }
    }
}

@Composable
private fun CautionBanner() {
    Row(
        Modifier.fillMaxWidth().padding(bottom = 6.dp)
            .background(Color(0xFFFFF3E0), RoundedCornerShape(10.dp)).padding(10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(Icons.Default.Warning, null, tint = Color(0xFFE65100), modifier = Modifier.size(20.dp))
        Spacer(Modifier.width(8.dp))
        Text("Sesetengah padanan tidak tepat. Pastikan nama syarikat dan produk sama dengan " +
            "pada pembungkusan sebelum memilih.", fontSize = 12.sp)
    }
}

@Composable
private fun CandidateRow(c: ProductCandidate, selected: Boolean, onClick: () -> Unit) {
    val expired = c.toHalalProduct().isExpired()
    Card(
        Modifier.fillMaxWidth().padding(vertical = 4.dp).clickable(onClick = onClick),
        border = BorderStroke(if (selected) 2.dp else 1.dp, if (selected) Green else Color(0xFFDDDDDD)),
        colors = CardDefaults.cardColors(containerColor = Color.White),
    ) {
        Row(Modifier.padding(12.dp)) {
            RadioButton(selected = selected, onClick = onClick)
            Column(Modifier.weight(1f)) {
                Text(c.productName.ifBlank { c.company }, fontWeight = FontWeight.SemiBold)
                Text(c.company, fontSize = 12.sp, color = Color.DarkGray)
                Spacer(Modifier.height(4.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    if (c.brand.isNotBlank()) Chip(c.brand, Color(0xFF546E7A))
                    if (c.votes > 0) Chip("✓ ${c.votes} pengguna pilih", Color(0xFF2E7D32))
                    if (c.needsCaution) Chip("Brand tidak tepat", Color(0xFFE65100))
                    if (expired) Chip("Sijil tamat ${c.expiry}", Color(0xFFC62828))
                }
            }
        }
    }
}

@Composable
private fun Chip(text: String, color: Color) {
    Text(
        text, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = color,
        modifier = Modifier.background(color.copy(alpha = 0.1f), RoundedCornerShape(10.dp))
            .padding(horizontal = 8.dp, vertical = 2.dp),
    )
}

// ─────────────────────────────────────────────────────────────────────────────
// Halaman status halal untuk produk yang DIPILIH pengguna
// ─────────────────────────────────────────────────────────────────────────────
@Composable
private fun HalalStatusDialog(s: StatusRequest, onDismiss: () -> Unit) {
    val p = s.product
    val expired = p.isExpired()
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            Column(Modifier.fillMaxSize()) {
                TopAppBar(
                    title = { Text("Status Halal") },
                    navigationIcon = { IconButton(onClick = onDismiss) { Icon(Icons.Default.ArrowBack, "Kembali") } },
                    colors = TopAppBarDefaults.topAppBarColors(containerColor = Green,
                        titleContentColor = Color.White, navigationIconContentColor = Color.White),
                )
                Column(Modifier.verticalScroll(rememberScrollState()).padding(20.dp)) {
                    Column(
                        Modifier.fillMaxWidth()
                            .background(if (expired) Color(0xFFC62828) else Green, RoundedCornerShape(16.dp))
                            .padding(20.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Icon(if (expired) Icons.Default.EventBusy else Icons.Default.Verified, null,
                            tint = Color.White, modifier = Modifier.size(48.dp))
                        Text(if (expired) "SIJIL HALAL TELAH TAMAT" else "DALAM DIREKTORI HALAL JAKIM",
                            color = Color.White, fontWeight = FontWeight.Bold, fontSize = 17.sp,
                            textAlign = TextAlign.Center)
                        Text(if (expired) "Tamat pada ${p.expiry}. Semak status terkini di halal.gov.my"
                             else "Sah sehingga ${p.expiry.ifBlank { "-" }}",
                            color = Color.White.copy(alpha = 0.8f), fontSize = 13.sp, textAlign = TextAlign.Center)
                    }
                    if (s.votes > 0) {
                        Spacer(Modifier.height(12.dp))
                        Text("👥 ${s.votes} pengguna memadankan produk ini", color = Color(0xFF2E7D32), fontSize = 13.sp)
                    }
                    if (s.caution) {
                        Spacer(Modifier.height(12.dp))
                        Text("Padanan brand tidak tepat. Pastikan nama syarikat di bawah sama dengan " +
                            "yang tertera pada pembungkusan.", fontSize = 12.sp,
                            modifier = Modifier.background(Color(0xFFFFF3E0), RoundedCornerShape(10.dp)).padding(10.dp))
                    }
                    Spacer(Modifier.height(16.dp))
                    DetailRow("Produk", p.productName)
                    DetailRow("Brand", p.brand)
                    DetailRow("Syarikat", p.company)
                    DetailRow("Kategori", p.category)
                    DetailRow("Kod Syarikat", p.compCode)
                    DetailRow("Alamat", p.address)
                    Text("Maklumat daripada direktori halal JAKIM. Sentiasa pastikan logo halal tertera " +
                        "pada pembungkusan.", fontSize = 12.sp, color = Color.Gray)
                }
            }
        }
    }
}

@Composable
private fun DetailRow(label: String, value: String) {
    if (value.isBlank()) return
    Column(Modifier.padding(bottom = 12.dp)) {
        Text(label, fontSize = 12.sp, color = Color.Gray)
        Text(value, fontSize = 15.sp)
        HorizontalDivider(Modifier.padding(top = 8.dp))
    }
}
