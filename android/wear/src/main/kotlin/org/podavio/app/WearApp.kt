package org.podavio.app

import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.activity.compose.BackHandler
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.wear.compose.foundation.SwipeToDismissValue
import androidx.wear.compose.foundation.rememberSwipeToDismissBoxState
import androidx.wear.compose.material.Button
import androidx.wear.compose.material.Chip
import androidx.wear.compose.material.Colors
import androidx.wear.compose.material.MaterialTheme
import androidx.wear.compose.material.PositionIndicator
import androidx.wear.compose.material.Scaffold
import androidx.wear.compose.material.ScalingLazyColumn
import androidx.wear.compose.material.SwipeToDismissBox
import androidx.wear.compose.material.Text
import androidx.wear.compose.material.TimeText
import androidx.wear.compose.material.items
import androidx.wear.compose.material.rememberScalingLazyListState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private sealed class WearScreen {
    data object Home : WearScreen()
    data object Player : WearScreen()
    data object Unread : WearScreen()
    data object Downloads : WearScreen()
    data object Subscriptions : WearScreen()
    data class Episodes(val podcastId: Long) : WearScreen()
}

@Composable
fun WearApp(onAddFeed: () -> Unit) {
    var stack by remember { mutableStateOf(listOf<WearScreen>(WearScreen.Home)) }
    val pending by MainActivity.pendingFeed.collectAsState()
    val revision by WearStore.revision.collectAsState()
    val context = LocalContext.current
    var feedStatus by remember { mutableStateOf("") }
    LaunchedEffect(pending) {
        val url = pending ?: return@LaunchedEffect
        MainActivity.pendingFeed.value = null
        feedStatus = context.getString(R.string.adding_feed)
        feedStatus =
            try {
                withContext(Dispatchers.IO) { WearStore.subscribe(url) }
                WatchSync.pushWatch(context)
                ""
            } catch (_: Exception) {
                context.getString(R.string.feed_failed)
            }
    }
    fun open(screen: WearScreen) {
        stack = stack + screen
    }
    fun pop() {
        if (stack.size > 1) stack = stack.dropLast(1)
    }
    MaterialTheme(colors = podavioColors()) {
        val current = stack.last()
        val previous = stack.getOrNull(stack.lastIndex - 1)
        BackHandler(enabled = previous != null, onBack = { pop() })
        if (previous == null) {
            WearDestination(
                screen = current,
                revision = revision,
                feedStatus = feedStatus,
                onOpen = ::open,
                onAddFeed = onAddFeed,
            )
        } else {
            key(stack.size, current) {
                val dismissState = rememberSwipeToDismissBoxState()
                var dismissed by remember { mutableStateOf(false) }
                LaunchedEffect(dismissState.currentValue) {
                    if (!dismissed && dismissState.currentValue == SwipeToDismissValue.Dismissed) {
                        dismissed = true
                        pop()
                    }
                }
                SwipeToDismissBox(state = dismissState) { isBackground ->
                    WearDestination(
                        screen = if (isBackground) previous else current,
                        revision = revision,
                        feedStatus = feedStatus,
                        onOpen = ::open,
                        onAddFeed = onAddFeed,
                    )
                }
            }
        }
    }
}

@Composable
private fun WearDestination(
    screen: WearScreen,
    revision: Int,
    feedStatus: String,
    onOpen: (WearScreen) -> Unit,
    onAddFeed: () -> Unit,
) {
    val context = LocalContext.current
    when (screen) {
        WearScreen.Home ->
            HomeScreen(
                revision = revision,
                feedStatus = feedStatus,
                onOpen = onOpen,
                onAddFeed = onAddFeed,
            )
        WearScreen.Player -> PlayerScreen()
        WearScreen.Unread ->
            EpisodeListScreen(
                title = stringResource(R.string.unread),
                episodes = WearStore.db.unread(),
                revision = revision,
                onPlay = {
                    play(context, it)
                    onOpen(WearScreen.Player)
                },
            )
        WearScreen.Downloads ->
            EpisodeListScreen(
                title = stringResource(R.string.downloads),
                episodes = WearStore.db.downloads(),
                revision = revision,
                onPlay = {
                    play(context, it)
                    onOpen(WearScreen.Player)
                },
            )
        WearScreen.Subscriptions ->
            SubscriptionsScreen(
                revision = revision,
                onOpen = { onOpen(WearScreen.Episodes(it)) },
            )
        is WearScreen.Episodes ->
            EpisodeListScreen(
                title = WearStore.db.podcast(screen.podcastId)?.title.orEmpty(),
                episodes = WearStore.db.episodes(screen.podcastId),
                revision = revision,
                onPlay = {
                    play(context, it)
                    onOpen(WearScreen.Player)
                },
            )
    }
}

@Composable
private fun HomeScreen(
    revision: Int,
    feedStatus: String,
    onOpen: (WearScreen) -> Unit,
    onAddFeed: () -> Unit,
) {
    val playback by PlaybackService.playback.collectAsState()
    val syncStatus by WatchSync.status.collectAsState()
    val reachable by WatchSync.phoneReachable.collectAsState()
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val listState = rememberScalingLazyListState()
    val resume = remember(revision) { WearStore.db.continueEpisode() }
    val playingEpisode = remember(revision, playback.episodeId) {
        if (playback.episodeId == 0L) null else WearStore.db.episode(playback.episodeId)
    }
    val homeCover = playback.imageUrl ?: playingEpisode?.imageUrl ?: resume?.imageUrl
    val phoneAway = stringResource(R.string.phone_away)
    Scaffold(
        timeText = { TimeText() },
        positionIndicator = { PositionIndicator(scalingLazyListState = listState) },
    ) {
        ScalingLazyColumn(modifier = Modifier.fillMaxSize(), state = listState) {
            item {
                if (homeCover.isNullOrBlank()) {
                    Image(
                        painter = painterResource(R.drawable.ic_podavio_wave),
                        contentDescription = "Podavio",
                        modifier = Modifier.width(92.dp).height(34.dp),
                    )
                } else {
                    WearCover(url = homeCover, size = 72.dp, radius = 12.dp)
                }
            }
            item {
                Text(
                    text =
                        if (playback.episodeId != 0L) playback.title
                        else stringResource(R.string.nothing_playing),
                    style = MaterialTheme.typography.title3,
                    textAlign = TextAlign.Center,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            if (playback.episodeId != 0L) {
                item { WideButton(stringResource(R.string.now_playing)) { onOpen(WearScreen.Player) } }
            } else if (resume != null) {
                item {
                    WideButton(stringResource(R.string.continue_listening)) {
                        play(context, resume)
                        onOpen(WearScreen.Player)
                    }
                }
            }
            item { WideButton(stringResource(R.string.unread)) { onOpen(WearScreen.Unread) } }
            item { WideButton(stringResource(R.string.downloads)) { onOpen(WearScreen.Downloads) } }
            item { WideButton(stringResource(R.string.subscriptions)) { onOpen(WearScreen.Subscriptions) } }
            item { WideButton(stringResource(R.string.add_feed), onAddFeed) }
            item {
                WideButton(stringResource(R.string.sync)) {
                    scope.launch {
                        if (!reachable) WatchSync.phoneReachable.value = false
                        runCatching { WatchSync.requestLibrary(context) }
                    }
                }
            }
            val note = feedStatus.ifBlank { syncStatus }.ifBlank {
                if (reachable) "" else phoneAway
            }
            if (note.isNotBlank()) {
                item {
                    Text(
                        text = note,
                        style = MaterialTheme.typography.body2,
                        textAlign = TextAlign.Center,
                    )
                }
            }
        }
    }
}

@Composable
private fun SubscriptionsScreen(revision: Int, onOpen: (Long) -> Unit) {
    val podcasts = remember(revision) { WearStore.db.podcasts() }
    val listState = rememberScalingLazyListState()
    Scaffold(
        timeText = { TimeText() },
        positionIndicator = { PositionIndicator(scalingLazyListState = listState) },
    ) {
        ScalingLazyColumn(modifier = Modifier.fillMaxSize(), state = listState) {
            if (podcasts.isEmpty()) {
                item { Text(stringResource(R.string.empty), textAlign = TextAlign.Center) }
            }
            items(podcasts.size) { index ->
                val podcast = podcasts[index]
                Chip(
                    icon = { WearCover(url = podcast.imageUrl, size = 32.dp, radius = 6.dp) },
                    label = { Text(podcast.title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    secondaryLabel =
                        if (podcast.author.isBlank()) null
                        else {
                            { Text(podcast.author, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                        },
                    onClick = { onOpen(podcast.id) },
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }
    }
}

@Composable
private fun EpisodeListScreen(
    title: String,
    episodes: List<WearEpisode>,
    revision: Int,
    onPlay: (WearEpisode) -> Unit,
) {
    val rows = remember(revision, title) { episodes }
    val listState = rememberScalingLazyListState()
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val reachable by WatchSync.phoneReachable.collectAsState()
    val downloadsLabel = stringResource(R.string.downloads)
    Scaffold(
        timeText = { TimeText() },
        positionIndicator = { PositionIndicator(scalingLazyListState = listState) },
    ) {
        ScalingLazyColumn(modifier = Modifier.fillMaxSize(), state = listState) {
            item {
                Text(title, style = MaterialTheme.typography.title3, textAlign = TextAlign.Center)
            }
            if (rows.isEmpty()) {
                item { Text(stringResource(R.string.empty), textAlign = TextAlign.Center) }
            }
            items(rows.size) { index ->
                val episode = rows[index]
                Chip(
                    icon = { WearCover(url = episode.imageUrl, size = 32.dp, radius = 6.dp) },
                    label = { Text(episode.title, maxLines = 2, overflow = TextOverflow.Ellipsis) },
                    secondaryLabel = {
                        Text(
                            if (episode.downloadPath != null) downloadsLabel
                            else episode.feedUrl,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    },
                    onClick = { onPlay(episode) },
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            if (rows.isNotEmpty()) {
                item {
                    WideButton(stringResource(R.string.download)) {
                        WearScheduler.download(context, rows.first().id)
                    }
                }
                if (reachable) {
                    item {
                        WideButton(stringResource(R.string.download_from_phone)) {
                            scope.launch { WatchSync.requestFile(context, rows.first()) }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun PlayerScreen() {
    val playback by PlaybackService.playback.collectAsState()
    val listState = rememberScalingLazyListState()
    Scaffold(
        timeText = { TimeText() },
        positionIndicator = { PositionIndicator(scalingLazyListState = listState) },
    ) {
        ScalingLazyColumn(modifier = Modifier.fillMaxSize(), state = listState) {
            item {
                WearCover(url = playback.imageUrl, size = 96.dp, radius = 14.dp)
            }
            item {
                Text(
                    playback.title.ifBlank { stringResource(R.string.nothing_playing) },
                    style = MaterialTheme.typography.title3,
                    textAlign = TextAlign.Center,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            item {
                Text(
                    playback.podcast,
                    style = MaterialTheme.typography.body2,
                    textAlign = TextAlign.Center,
                    maxLines = 2,
                )
            }
            item {
                WideButton(
                    if (playback.playing) stringResource(R.string.pause) else stringResource(R.string.play),
                ) { PlaybackService.instance?.toggle() }
            }
            item { WideButton(stringResource(R.string.skip_back)) { PlaybackService.instance?.skip(-15_000) } }
            item { WideButton(stringResource(R.string.skip_forward)) { PlaybackService.instance?.skip(30_000) } }
            item {
                WideButton("${stringResource(R.string.speed)} ${playback.speed}x") {
                    PlaybackService.instance?.cycleSpeed()
                }
            }
        }
    }
}

private fun play(context: android.content.Context, episode: WearEpisode) {
    PlaybackService.start(context)
    PlaybackService.instance?.playEpisode(episode)
        ?: context.startService(
            android.content.Intent(context, PlaybackService::class.java).putExtra("episodeId", episode.id),
        )
}

@Composable
private fun WideButton(label: String, onClick: () -> Unit) {
    Button(onClick = onClick, modifier = Modifier.fillMaxWidth()) {
        Text(label)
    }
}

private fun podavioColors() =
    Colors(
        primary = Color(0xFF2E895D),
        primaryVariant = Color(0xFF1F6B48),
        secondary = Color(0xFF2E895D),
        secondaryVariant = Color(0xFF1F6B48),
        background = Color.Black,
        surface = Color(0xFF141414),
        error = Color(0xFFED2939),
        onPrimary = Color.White,
        onSecondary = Color.White,
        onBackground = Color.White,
        onSurface = Color.White,
        onSurfaceVariant = Color(0xFFBDBDBD),
        onError = Color.White,
    )
