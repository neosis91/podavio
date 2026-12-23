package org.podavio.app.wear

import java.io.ByteArrayInputStream
import javax.xml.parsers.DocumentBuilderFactory
import org.w3c.dom.Element
import org.w3c.dom.Node

data class WearFeed(
    val title: String,
    val author: String,
    val imageUrl: String?,
    val episodes: List<WearFeedEpisode>,
)

data class WearFeedEpisode(
    val guid: String,
    val title: String,
    val audioUrl: String,
)

object RssParser {
    fun parse(xml: ByteArray): WearFeed {
        val factory = DocumentBuilderFactory.newInstance()
        factory.isNamespaceAware = true
        val document = factory.newDocumentBuilder().parse(ByteArrayInputStream(xml))
        val channel =
            document.getElementsByTagName("channel").item(0) as? Element
                ?: throw IllegalArgumentException("channel")
        val title = childText(channel, "title").ifBlank { "Podcast" }
        val author =
            childTextNs(channel, "itunes", "author").ifBlank {
                childText(channel, "author")
            }
        val imageUrl =
            childAttrNs(channel, "itunes", "image", "href")
                ?: imageUrl(channel)
        val episodes = ArrayList<WearFeedEpisode>()
        val items = channel.getElementsByTagName("item")
        for (index in 0 until items.length) {
            val item = items.item(index) as? Element ?: continue
            val audioUrl = enclosureUrl(item) ?: continue
            val guid = childText(item, "guid").ifBlank { audioUrl }
            val episodeTitle = childText(item, "title").ifBlank { guid }
            episodes.add(WearFeedEpisode(guid, episodeTitle, audioUrl))
        }
        return WearFeed(title, author, imageUrl, episodes)
    }

    private fun enclosureUrl(item: Element): String? {
        val nodes = item.getElementsByTagName("enclosure")
        for (index in 0 until nodes.length) {
            val node = nodes.item(index) as? Element ?: continue
            val url = node.getAttribute("url").trim()
            if (url.isNotEmpty()) return url
        }
        return null
    }

    private fun imageUrl(channel: Element): String? {
        val images = channel.getElementsByTagName("image")
        for (index in 0 until images.length) {
            val image = images.item(index) as? Element ?: continue
            val url = childText(image, "url")
            if (url.isNotEmpty()) return url
        }
        return childAttrNs(channel, "itunes", "image", "href")
    }

    private fun childText(parent: Element, name: String): String {
        val children = parent.childNodes
        for (index in 0 until children.length) {
            val node = children.item(index)
            if (node.nodeType == Node.ELEMENT_NODE && node.nodeName == name) {
                return node.textContent?.trim().orEmpty()
            }
        }
        return ""
    }

    private fun childTextNs(parent: Element, prefix: String, local: String): String {
        val children = parent.childNodes
        for (index in 0 until children.length) {
            val node = children.item(index)
            if (node.nodeType != Node.ELEMENT_NODE) continue
            if (node.localName == local || node.nodeName == "$prefix:$local") {
                return node.textContent?.trim().orEmpty()
            }
        }
        return ""
    }

    private fun childAttrNs(
        parent: Element,
        prefix: String,
        local: String,
        attr: String,
    ): String? {
        val children = parent.childNodes
        for (index in 0 until children.length) {
            val node = children.item(index) as? Element ?: continue
            if (node.localName == local || node.nodeName == "$prefix:$local") {
                val value = node.getAttribute(attr).trim()
                if (value.isNotEmpty()) return value
            }
        }
        return null
    }
}
