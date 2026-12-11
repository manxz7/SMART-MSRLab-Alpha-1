package com.smart.msrlab.data.model

import com.google.gson.annotations.SerializedName

/**
 * Model untuk MODULE DIKONGSI "kenal pasti produk + belajar dari pengguna"
 * (sepadan dengan flutter/lib/services/product_match_service.dart).
 *
 * Endpoint server (backend/api.py):
 *   GET  /candidates      → senarai produk JAKIM yang brand-nya sepadan
 *   POST /scan-feedback   → simpan pilihan pengguna ("train")
 *   POST /identify-shelf  → baca nama sehingga 12 crop sekaligus (Live Scan Rak)
 */

/** Satu calon dalam senarai "Produk mana yang anda lihat?" — rekod JAKIM + undi. */
data class ProductCandidate(
    @SerializedName("id")           val id: Int = 0,
    @SerializedName("category")     val category: String = "",
    @SerializedName("comp_code")    val compCode: String = "",
    @SerializedName("company")      val company: String = "",
    @SerializedName("brand")        val brand: String = "",
    @SerializedName("product_name") val productName: String = "",
    @SerializedName("address")      val address: String = "",
    @SerializedName("expiry")       val expiry: String = "",
    /** Berapa kali pengguna lain memilih produk ini untuk bacaan yang sama. */
    @SerializedName("votes")        val votes: Int = 0,
    /**
     * Cara brand dipadankan:
     *   brand_exact / brand_word — dipercayai
     *   product_name / brand_fuzzy — perlu berhati-hati (app papar amaran)
     */
    @SerializedName("match_type")   val matchType: String = "brand_exact",
) {
    val needsCaution: Boolean get() = matchType == "brand_fuzzy" || matchType == "product_name"

    fun toHalalProduct() = HalalProduct(
        id = id, category = category, compCode = compCode, company = company,
        brand = brand, productName = productName, address = address, expiry = expiry,
    )
}

/** Jawapan GET /candidates */
data class CandidateResponse(
    @SerializedName("brand_found") val brandFound: Boolean = false,
    @SerializedName("candidates")  val candidates: List<ProductCandidate> = emptyList(),
)

/** Satu item jawapan POST /identify-shelf */
data class ShelfItem(
    @SerializedName("index")     val index: Int = 0,
    @SerializedName("readable")  val readable: Boolean = false,
    @SerializedName("brand")     val brand: String = "",
    @SerializedName("product")   val product: String = "",
    @SerializedName("label")     val label: String = "",
    @SerializedName("suggested") val suggested: ProductCandidate? = null,
)

data class ShelfResponse(
    @SerializedName("count") val count: Int = 0,
    @SerializedName("items") val items: List<ShelfItem> = emptyList(),
)

/** Jawapan POST /scan-feedback */
data class FeedbackResponse(
    @SerializedName("saved")     val saved: Boolean = false,
    @SerializedName("votes")     val votes: Int = 0,
    @SerializedName("confirmed") val confirmed: Boolean = false,
)
