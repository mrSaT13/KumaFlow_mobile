package com.kumaflow.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.drawable.AnimatedVectorDrawable
import android.graphics.drawable.TransitionDrawable
import android.os.Build
import android.os.Bundle
import android.support.v4.media.MediaBrowserCompat
import android.support.v4.media.MediaDescriptionCompat
import android.support.v4.media.MediaMetadataCompat
import android.support.v4.media.session.MediaSessionCompat
import android.support.v4.media.session.PlaybackStateCompat
import androidx.core.app.NotificationCompat
import androidx.media.MediaBrowserServiceCompat
import androidx.media.session.MediaButtonReceiver
import android.media.AudioManager
import android.util.Log
import androidx.media.VolumeProviderCompat
import kotlinx.coroutines.*
import java.net.URL
import kotlin.math.roundToInt

class MusicService : MediaBrowserServiceCompat() {

    companion object {
        private const val TAG = "MusicService"
        private const val CHANNEL_ID = "kumaflow_music_channel"
        private const val NOTIFICATION_ID = 1
        private const val MY_MEDIA_ROOT_ID = "media_root_id"
        private const val MY_EMPTY_MEDIA_ROOT_ID = "empty_root_id"
        
        // Like/Dislike action constants (added in API 33, use numeric values for compatibility)
        private const val ACTION_LIKE = 1L shl 43
        private const val ACTION_DISLIKE = 1L shl 44
        
        const val MEDIA_ID_ROOT = "ROOT"
        const val MEDIA_ID_WAVE = "WAVE"
        const val MEDIA_ID_RECENT = "RECENT"
        const val MEDIA_ID_ALBUMS = "ALBUMS"
        const val MEDIA_ID_ARTISTS = "ARTISTS"
        const val MEDIA_ID_PLAYLISTS = "PLAYLISTS"
        const val MEDIA_ID_SEARCH = "SEARCH"
        const val MEDIA_ID_SONGS = "SONGS"
        
        @Volatile
        private var instance: MusicService? = null
        
        fun getInstance(): MusicService? = instance

        // Негативный кэш обложек: TTL повтора битого URL + HTTP-таймауты
        // + даунсемпл (см. failedArtworkAt).
        const val FAILED_ARTWORK_TTL_MS = 10 * 60 * 1000L
        const val ARTWORK_HTTP_TIMEOUT_MS = 8000
        const val ARTWORK_MAX_SIZE = 512
    }

    private lateinit var mediaSession: MediaSessionCompat
    private lateinit var stateBuilder: PlaybackStateCompat.Builder
    private val serviceScope = CoroutineScope(Dispatchers.Main + SupervisorJob())
    
    private var currentSongId: String? = null
    private var currentTitle: String = ""
    private var currentArtist: String = ""
    private var currentAlbum: String = ""
    private var currentArtworkUrl: String? = null
    private var currentArtworkBitmap: Bitmap? = null
    private var currentDuration: Long = 0
    private var currentPosition: Long = 0
    private var isPlaying: Boolean = false
    private var volumeProvider: VolumeProviderCompat? = null
    private var upnpExpectedVolume = 0
    
    private var currentLyricsLine: String? = null
    private var hasLyrics: Boolean = false
    
    private var isLoadingArtwork: Boolean = false
    private var lastLoadedArtworkUrl: String? = null
    // Негативный кэш обложек: URL, который не скачался/не декодировался
    // (502 сервера, битый ответ), не дёргаем повторно 10 минут. Иначе каждая
    // строка синк-текста (updateLyrics) заново качала и декодировала
    // полноразмерную обложку вхолостую: LOS 20–50МБ, шторм GC, лаги и жор
    // памяти (факт 15.10.2026: Failed to decode в цикле + 242МБ heap).
    private val failedArtworkAt = mutableMapOf<String, Long>()
    private var loadingArtworkUrl: String? = null

    private val mediaItems = mutableListOf<MediaBrowserCompat.MediaItem>()
    private val myWave = mutableListOf<MediaBrowserCompat.MediaItem>()
    private val recentSongs = mutableListOf<MediaBrowserCompat.MediaItem>()
    private val albums = mutableListOf<MediaBrowserCompat.MediaItem>()
    private val artists = mutableListOf<MediaBrowserCompat.MediaItem>()
    private val playlists = mutableListOf<MediaBrowserCompat.MediaItem>()
    
    private val albumSongsCache = mutableMapOf<String, MutableList<MediaBrowserCompat.MediaItem>>()
    private val artistAlbumsCache = mutableMapOf<String, MutableList<MediaBrowserCompat.MediaItem>>()
    private val playlistSongsCache = mutableMapOf<String, MutableList<MediaBrowserCompat.MediaItem>>()
    
    private val pendingAlbumResults = mutableMapOf<String, Result<MutableList<MediaBrowserCompat.MediaItem>>>()
    private val pendingArtistResults = mutableMapOf<String, Result<MutableList<MediaBrowserCompat.MediaItem>>>()
    private val pendingPlaylistResults = mutableMapOf<String, Result<MutableList<MediaBrowserCompat.MediaItem>>>()
    private val pendingSearchResults = mutableMapOf<String, Result<MutableList<MediaBrowserCompat.MediaItem>>>()

    override fun onCreate() {
        super.onCreate()
        instance = this
        Log.d(TAG, "MusicService onCreate")

        createNotificationChannel()
        initializeMediaSession()

        showIdleNotification()

        AndroidAutoPlugin.flushPendingLibraryData()
        
        AndroidAutoPlugin.requestLibraryData()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        Log.d(TAG, "MusicService onStartCommand action=${intent?.action}")
        MediaButtonReceiver.handleIntent(mediaSession, intent)
        return START_NOT_STICKY
    }

    private fun showIdleNotification() {
        val builder = NotificationCompat.Builder(this, CHANNEL_ID).apply {
            setContentTitle("KumaFlow")
            setContentText("Ready to play your music")
            setSmallIcon(R.drawable.ic_stat_music)
            setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            setColor(0xFF1DB954.toInt())
            setColorized(true)
            priority = NotificationCompat.PRIORITY_LOW
            
            val intent = packageManager.getLaunchIntentForPackage(packageName)
            val pendingIntent = PendingIntent.getActivity(
                this@MusicService, 0, intent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            setContentIntent(pendingIntent)
            
            setStyle(
                androidx.media.app.NotificationCompat.MediaStyle()
                    .setMediaSession(mediaSession.sessionToken)
                    .setShowActionsInCompactView()
            )
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, builder.build(), android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        } else {
            startForeground(NOTIFICATION_ID, builder.build())
        }
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "KumaFlow Music",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Music playback controls"
                setShowBadge(false)
            }
            
            val notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            notificationManager.createNotificationChannel(channel)
        }
    }

    private fun initializeMediaSession() {
        val mediaButtonIntent = Intent(Intent.ACTION_MEDIA_BUTTON)
        mediaButtonIntent.setClass(this, MediaButtonReceiver::class.java)
        val pendingIntent = PendingIntent.getBroadcast(
            this, 0, mediaButtonIntent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )

        mediaSession = MediaSessionCompat(this, "KumaFlowMusicService").apply {
            setFlags(
                MediaSessionCompat.FLAG_HANDLES_MEDIA_BUTTONS or
                MediaSessionCompat.FLAG_HANDLES_TRANSPORT_CONTROLS
            )

            stateBuilder = PlaybackStateCompat.Builder()
                .setActions(
                    PlaybackStateCompat.ACTION_PLAY or
                    PlaybackStateCompat.ACTION_PAUSE or
                    PlaybackStateCompat.ACTION_PLAY_PAUSE or
                    PlaybackStateCompat.ACTION_STOP or
                    PlaybackStateCompat.ACTION_SKIP_TO_NEXT or
                    PlaybackStateCompat.ACTION_SKIP_TO_PREVIOUS or
                    PlaybackStateCompat.ACTION_SEEK_TO or
                    PlaybackStateCompat.ACTION_PLAY_FROM_MEDIA_ID or
                    PlaybackStateCompat.ACTION_PLAY_FROM_SEARCH or
                    ACTION_LIKE or
                    ACTION_DISLIKE
                )
            
            setPlaybackState(stateBuilder.build())
            setCallback(MediaSessionCallback())
            setMediaButtonReceiver(pendingIntent)
            isActive = true
        }
        
        sessionToken = mediaSession.sessionToken
    }

    override fun onGetRoot(
        clientPackageName: String,
        clientUid: Int,
        rootHints: Bundle?
    ): BrowserRoot {
        val extras = Bundle().apply {
            putBoolean("android.media.browse.SEARCH_SUPPORTED", true)
        }
        return BrowserRoot(MEDIA_ID_ROOT, extras)
    }

    override fun onSearch(
        query: String,
        extras: Bundle?,
        result: Result<MutableList<MediaBrowserCompat.MediaItem>>
    ) {
        result.detach()
        pendingSearchResults[query] = result
        AndroidAutoPlugin.sendCommand("search", mapOf("query" to query))
        serviceScope.launch {
            delay(10000)
            pendingSearchResults.remove(query)?.sendResult(mutableListOf())
        }
    }

    fun updateSearchResults(query: String, songs: List<Map<String, Any>>) {
        val items = songs.map { song ->
            createPlayableMediaItem(
                song["id"] as? String ?: "",
                song["title"] as? String ?: "",
                song["artist"] as? String ?: "",
                song["album"] as? String ?: "",
                song["artworkUrl"] as? String
            )
        }.toMutableList()
        pendingSearchResults.remove(query)?.sendResult(items)
    }

    override fun onLoadChildren(
        parentId: String,
        result: Result<MutableList<MediaBrowserCompat.MediaItem>>
    ) {
        result.detach()
        
        serviceScope.launch {
            val items = when (parentId) {
                MEDIA_ID_ROOT -> getRootItems()
                MEDIA_ID_WAVE -> myWave
                MEDIA_ID_RECENT -> recentSongs
                MEDIA_ID_ALBUMS -> albums
                MEDIA_ID_ARTISTS -> artists
                MEDIA_ID_PLAYLISTS -> playlists
                else -> {
                    if (parentId.startsWith("album_")) {
                        val albumId = parentId.removePrefix("album_")
                        getAlbumSongsDynamic(albumId, result)
                        return@launch
                    } else if (parentId.startsWith("artist_")) {
                        val artistId = parentId.removePrefix("artist_")
                        getArtistAlbumsDynamic(artistId, result)
                        return@launch
                    } else if (parentId.startsWith("playlist_")) {
                        val playlistId = parentId.removePrefix("playlist_")
                        getPlaylistSongsDynamic(playlistId, result)
                        return@launch
                    } else {
                        mutableListOf()
                    }
                }
            }
            result.sendResult(items.toMutableList())
        }
    }

    private fun getRootItems(): List<MediaBrowserCompat.MediaItem> {
        val items = mutableListOf<MediaBrowserCompat.MediaItem>()
        // Первым — PLAYABLE «продолжить последний трек»: Samsung ResumeMedia-
        // Browser и медиа-виджет часов ищут в корне именно playable-элемент.
        try {
            val p = getSharedPreferences("kumaflow_widget", Context.MODE_PRIVATE)
            val lastId = p.getString("last_song_id", null)
            if (!lastId.isNullOrEmpty()) {
                items.add(
                    createPlayableMediaItem(
                        lastId,
                        p.getString("last_title", "") ?: "",
                        p.getString("last_artist", "") ?: "",
                        p.getString("last_album", "") ?: "",
                        p.getString("last_cover", null)
                    )
                )
            }
        } catch (_: Exception) {}
        items.addAll(
            listOf(
                createBrowsableMediaItem(
                    MEDIA_ID_WAVE,
                    "Моя волна",
                    "Персональный микс • ИИ",
                    R.drawable.ic_songs
                ),
                createBrowsableMediaItem(
                    MEDIA_ID_RECENT,
                    "Недавние",
                    "Недавно играло",
                    R.drawable.ic_recent
                ),
                createBrowsableMediaItem(
                    MEDIA_ID_ALBUMS,
                    "Альбомы",
                    "Ваша коллекция",
                    R.drawable.ic_albums
                ),
                createBrowsableMediaItem(
                    MEDIA_ID_ARTISTS,
                    "Артисты",
                    "Поиск по артисту",
                    R.drawable.ic_artists
                ),
                createBrowsableMediaItem(
                    MEDIA_ID_PLAYLISTS,
                    "Плейлисты",
                    "Ваши подборки",
                    R.drawable.ic_playlists
                )
            )
        )
        return items
    }

    private fun createBrowsableMediaItem(
        mediaId: String,
        title: String,
        subtitle: String,
        iconResId: Int = 0
    ): MediaBrowserCompat.MediaItem {
        val descriptionBuilder = MediaDescriptionCompat.Builder()
            .setMediaId(mediaId)
            .setTitle(title)
            .setSubtitle(subtitle)
        
        if (iconResId != 0) {
            descriptionBuilder.setIconUri(
                android.net.Uri.parse("android.resource://${packageName}/$iconResId")
            )
        }
        
        return MediaBrowserCompat.MediaItem(
            descriptionBuilder.build(),
            MediaBrowserCompat.MediaItem.FLAG_BROWSABLE
        )
    }
    
    private fun createBrowsableMediaItemWithArt(
        mediaId: String,
        title: String,
        subtitle: String,
        artworkUrl: String?
    ): MediaBrowserCompat.MediaItem {
        val descriptionBuilder = MediaDescriptionCompat.Builder()
            .setMediaId(mediaId)
            .setTitle(title)
            .setSubtitle(subtitle)
        
        if (artworkUrl?.isNotEmpty() == true) {
            descriptionBuilder.setIconUri(android.net.Uri.parse(artworkUrl))
        } else {
            descriptionBuilder.setIconUri(
                android.net.Uri.parse("android.resource://${packageName}/${R.drawable.ic_album_placeholder}")
            )
        }
        
        return MediaBrowserCompat.MediaItem(
            descriptionBuilder.build(),
            MediaBrowserCompat.MediaItem.FLAG_BROWSABLE
        )
    }

    private fun createPlayableMediaItem(
        mediaId: String,
        title: String,
        artist: String,
        album: String,
        artworkUrl: String?
    ): MediaBrowserCompat.MediaItem {
        val descriptionBuilder = MediaDescriptionCompat.Builder()
            .setMediaId(mediaId)
            .setTitle(title)
            .setSubtitle(artist)
            .setDescription(album)
        
        if (artworkUrl?.isNotEmpty() == true) {
            descriptionBuilder.setIconUri(android.net.Uri.parse(artworkUrl))
        } else {
            descriptionBuilder.setIconUri(
                android.net.Uri.parse("android.resource://${packageName}/${R.drawable.ic_album_placeholder}")
            )
        }
        
        return MediaBrowserCompat.MediaItem(
            descriptionBuilder.build(),
            MediaBrowserCompat.MediaItem.FLAG_PLAYABLE
        )
    }

    private suspend fun getAlbumSongs(albumId: String): List<MediaBrowserCompat.MediaItem> {
        return albumSongsCache[albumId] ?: emptyList()
    }

    private fun getAlbumSongsDynamic(albumId: String, result: Result<MutableList<MediaBrowserCompat.MediaItem>>) {
        albumSongsCache[albumId]?.let {
            result.sendResult(it)
            return
        }
        
        pendingAlbumResults[albumId] = result
        AndroidAutoPlugin.sendCommand("getAlbumSongs", mapOf("albumId" to albumId))
        
        serviceScope.launch {
            delay(10000)
            pendingAlbumResults.remove(albumId)?.sendResult(mutableListOf())
        }
    }

    private suspend fun getArtistAlbums(artistId: String): List<MediaBrowserCompat.MediaItem> {
        return artistAlbumsCache[artistId] ?: emptyList()
    }

    private fun getArtistAlbumsDynamic(artistId: String, result: Result<MutableList<MediaBrowserCompat.MediaItem>>) {
        artistAlbumsCache[artistId]?.let {
            result.sendResult(it)
            return
        }
        
        pendingArtistResults[artistId] = result
        AndroidAutoPlugin.sendCommand("getArtistAlbums", mapOf("artistId" to artistId))
        
        serviceScope.launch {
            delay(10000)
            pendingArtistResults.remove(artistId)?.sendResult(mutableListOf())
        }
    }

    private suspend fun getPlaylistSongs(playlistId: String): List<MediaBrowserCompat.MediaItem> {
        return playlistSongsCache[playlistId] ?: emptyList()
    }

    private fun getPlaylistSongsDynamic(playlistId: String, result: Result<MutableList<MediaBrowserCompat.MediaItem>>) {
        playlistSongsCache[playlistId]?.let {
            result.sendResult(it)
            return
        }
        
        pendingPlaylistResults[playlistId] = result
        AndroidAutoPlugin.sendCommand("getPlaylistSongs", mapOf("playlistId" to playlistId))
        
        serviceScope.launch {
            delay(10000)
            pendingPlaylistResults.remove(playlistId)?.sendResult(mutableListOf())
        }
    }
    
    fun updateAlbumSongs(albumId: String, songs: List<Map<String, Any>>) {
        val items = songs.map { song ->
            createPlayableMediaItem(
                song["id"] as? String ?: "",
                song["title"] as? String ?: "",
                song["artist"] as? String ?: "",
                song["album"] as? String ?: "",
                song["artworkUrl"] as? String
            )
        }.toMutableList()
        
        albumSongsCache[albumId] = items
        pendingAlbumResults.remove(albumId)?.sendResult(items)
    }
    
    fun updateArtistAlbums(artistId: String, albumList: List<Map<String, Any>>) {
        val items = albumList.map { album ->
            createBrowsableMediaItemWithArt(
                "album_${album["id"]}",
                album["name"] as? String ?: "",
                album["artist"] as? String ?: "",
                album["artworkUrl"] as? String
            )
        }.toMutableList()
        
        artistAlbumsCache[artistId] = items
        pendingArtistResults.remove(artistId)?.sendResult(items)
    }
    
    fun updatePlaylistSongs(playlistId: String, songs: List<Map<String, Any>>) {
        val items = songs.map { song ->
            createPlayableMediaItem(
                song["id"] as? String ?: "",
                song["title"] as? String ?: "",
                song["artist"] as? String ?: "",
                song["album"] as? String ?: "",
                song["artworkUrl"] as? String
            )
        }.toMutableList()
        
        playlistSongsCache[playlistId] = items
        pendingPlaylistResults.remove(playlistId)?.sendResult(items)
    }

    fun updateMyWave(songs: List<Map<String, Any>>) {
        myWave.clear()
        songs.forEach { song ->
            myWave.add(createPlayableMediaItem(
                song["id"] as? String ?: "",
                song["title"] as? String ?: "",
                song["artist"] as? String ?: "",
                song["album"] as? String ?: "",
                song["artworkUrl"] as? String
            ))
        }
        val extras = Bundle().apply {
            putBoolean("android.media.browse.ANIMATED", true)
            putString("android.media.browse.TRANSITION", "slide")
        }
        notifyChildrenChanged(MEDIA_ID_WAVE, extras)
        // also notify root so Auto refreshes first level badge
        notifyChildrenChanged(MEDIA_ID_ROOT, Bundle())
    }

    fun updateRecentSongs(songs: List<Map<String, Any>>) {
        recentSongs.clear()
        songs.forEach { song ->
            recentSongs.add(createPlayableMediaItem(
                song["id"] as? String ?: "",
                song["title"] as? String ?: "",
                song["artist"] as? String ?: "",
                song["album"] as? String ?: "",
                song["artworkUrl"] as? String
            ))
        }
        val extras = Bundle().apply {
            putBoolean("android.media.browse.ANIMATED", true)
            putString("android.media.browse.TRANSITION", "slide")
        }
        notifyChildrenChanged(MEDIA_ID_RECENT, extras)
    }

    fun updateAlbums(albumList: List<Map<String, Any>>) {
        albums.clear()
        albumList.forEach { album ->
            albums.add(createBrowsableMediaItemWithArt(
                "album_${album["id"]}",
                album["name"] as? String ?: "",
                album["artist"] as? String ?: "",
                album["artworkUrl"] as? String
            ))
        }
        val extras = Bundle().apply {
            putBoolean("android.media.browse.ANIMATED", true)
            putString("android.media.browse.TRANSITION", "fade")
        }
        notifyChildrenChanged(MEDIA_ID_ALBUMS, extras)
    }

    fun updateArtists(artistList: List<Map<String, Any>>) {
        artists.clear()
        artistList.forEach { artist ->
            artists.add(createBrowsableMediaItem(
                "artist_${artist["id"]}",
                artist["name"] as? String ?: "",
                "${artist["albumCount"] ?: 0} albums"
            ))
        }
        val extras = Bundle().apply {
            putBoolean("android.media.browse.ANIMATED", true)
            putString("android.media.browse.TRANSITION", "slide")
        }
        notifyChildrenChanged(MEDIA_ID_ARTISTS, extras)
    }

    fun updatePlaylists(playlistList: List<Map<String, Any>>) {
        playlists.clear()
        playlistList.forEach { playlist ->
            playlists.add(createBrowsableMediaItemWithArt(
                "playlist_${playlist["id"]}",
                playlist["name"] as? String ?: "",
                "${playlist["songCount"] ?: 0} songs",
                playlist["artworkUrl"] as? String
            ))
        }
        val extras = Bundle().apply {
            putBoolean("android.media.browse.ANIMATED", true)
            putString("android.media.browse.TRANSITION", "fade")
        }
        notifyChildrenChanged(MEDIA_ID_PLAYLISTS, extras)
    }

    fun updatePlaybackState(
        songId: String?,
        title: String,
        artist: String,
        album: String,
        artworkUrl: String?,
        duration: Long,
        position: Long,
        playing: Boolean
    ) {
        val songChanged = songId != currentSongId
        val metadataChanged = songChanged
            || title != currentTitle
            || artist != currentArtist
            || album != currentAlbum
            || artworkUrl != currentArtworkUrl
            || duration != currentDuration

        if (songChanged) {
            lastLoadedArtworkUrl = null
        }

        currentSongId = songId
        currentTitle = title
        currentArtist = artist
        currentAlbum = album
        currentArtworkUrl = artworkUrl
        currentDuration = duration
        currentPosition = position
        isPlaying = playing

        // Запоминаем последний трек: Samsung/часы при «Воспроизвести музыку»
        // листают root MediaBrowserService и ищут PLAYABLE-элемент. Раньше в
        // корне были только категории (все BROWSABLE) — отсюда «нет
        // поддерживаемых приложений».
        if (songId != null && songId.isNotEmpty()) {
            try {
                getSharedPreferences("kumaflow_widget", Context.MODE_PRIVATE)
                    .edit()
                    .putString("last_song_id", songId)
                    .putString("last_title", title)
                    .putString("last_artist", artist)
                    .putString("last_album", album)
                    .putString("last_cover", artworkUrl)
                    .apply()
            } catch (_: Exception) {}
        }

        if (metadataChanged) {
            updateMediaSessionMetadata()
        }
        updateMediaSessionPlaybackState()
        showNotification()
    }

    private fun updateMediaSessionMetadata() {
        Log.d(TAG, "updateMediaSessionMetadata: song=$currentTitle, artworkUrl=$currentArtworkUrl")
        
        val metadataBuilder = MediaMetadataCompat.Builder()
            .putString(MediaMetadataCompat.METADATA_KEY_MEDIA_ID, currentSongId)
            .putString(MediaMetadataCompat.METADATA_KEY_TITLE, currentTitle)
            .putString(MediaMetadataCompat.METADATA_KEY_ARTIST, currentArtist)
            .putString(MediaMetadataCompat.METADATA_KEY_ALBUM, currentAlbum)
            .putLong(MediaMetadataCompat.METADATA_KEY_DURATION, currentDuration)
            .putString(MediaMetadataCompat.METADATA_KEY_DISPLAY_TITLE, currentTitle)
            .putString(MediaMetadataCompat.METADATA_KEY_DISPLAY_ICON_URI, currentArtworkUrl)

        if (hasLyrics && !currentLyricsLine.isNullOrEmpty()) {
            metadataBuilder.putString(MediaMetadataCompat.METADATA_KEY_DISPLAY_SUBTITLE, currentLyricsLine)
        }

        val url = currentArtworkUrl

        if (!url.isNullOrEmpty() && url == lastLoadedArtworkUrl && currentArtworkBitmap != null) {
            Log.d(TAG, "updateMediaSessionMetadata: Artwork URL unchanged, reusing cached bitmap")
            val cachedMetadata = MediaMetadataCompat.Builder()
                .putString(MediaMetadataCompat.METADATA_KEY_MEDIA_ID, currentSongId)
                .putString(MediaMetadataCompat.METADATA_KEY_TITLE, currentTitle)
                .putString(MediaMetadataCompat.METADATA_KEY_ARTIST, currentArtist)
                .putString(MediaMetadataCompat.METADATA_KEY_ALBUM, currentAlbum)
                .putLong(MediaMetadataCompat.METADATA_KEY_DURATION, currentDuration)
                .putBitmap(MediaMetadataCompat.METADATA_KEY_ALBUM_ART, currentArtworkBitmap)
                .putString(MediaMetadataCompat.METADATA_KEY_DISPLAY_TITLE, currentTitle)
                .putString(MediaMetadataCompat.METADATA_KEY_DISPLAY_ICON_URI, url)
                .apply {
                    if (hasLyrics && !currentLyricsLine.isNullOrEmpty()) {
                        putString(MediaMetadataCompat.METADATA_KEY_DISPLAY_SUBTITLE, currentLyricsLine)
                    }
                }
                .build()
            mediaSession.setMetadata(cachedMetadata)
            return
        }

        if (url.isNullOrEmpty()) {
            Log.w(TAG, "updateMediaSessionMetadata: No artwork URL provided")
            if (currentArtworkBitmap != null) {
                Log.d(TAG, "updateMediaSessionMetadata: Using cached bitmap")
                val updatedMetadata = MediaMetadataCompat.Builder()
                    .putString(MediaMetadataCompat.METADATA_KEY_MEDIA_ID, currentSongId)
                    .putString(MediaMetadataCompat.METADATA_KEY_TITLE, currentTitle)
                    .putString(MediaMetadataCompat.METADATA_KEY_ARTIST, currentArtist)
                    .putString(MediaMetadataCompat.METADATA_KEY_ALBUM, currentAlbum)
                    .putLong(MediaMetadataCompat.METADATA_KEY_DURATION, currentDuration)
                    .putBitmap(MediaMetadataCompat.METADATA_KEY_ALBUM_ART, currentArtworkBitmap)
                    .putString(MediaMetadataCompat.METADATA_KEY_DISPLAY_TITLE, currentTitle)
                    .apply {
                        if (hasLyrics && !currentLyricsLine.isNullOrEmpty()) {
                            putString(MediaMetadataCompat.METADATA_KEY_DISPLAY_SUBTITLE, currentLyricsLine)
                        }
                    }
                    .build()
                mediaSession.setMetadata(updatedMetadata)
            } else {
                Log.d(TAG, "updateMediaSessionMetadata: No cached bitmap, setting metadata without artwork")
                mediaSession.setMetadata(metadataBuilder.build())
            }
            return
        }

        // Та же обложка уже грузится (гонка updateLyrics по строкам
        // синк-текста) — дубль не стартуем.
        if (isLoadingArtwork && loadingArtworkUrl == url) {
            Log.d(TAG, "updateMediaSessionMetadata: artwork already loading, skip duplicate: $url")
            return
        }
        isLoadingArtwork = true
        setBufferingState(true)
        loadingArtworkUrl = url
        // Недавно уже падал на этом URL — не качаем вхолостую,
        // метаданные без арта (попробуем снова через TTL).
        val failedAt = synchronized(failedArtworkAt) { failedArtworkAt[url] }
        if (failedAt != null && System.currentTimeMillis() - failedAt < FAILED_ARTWORK_TTL_MS) {
            Log.d(TAG, "updateMediaSessionMetadata: artwork recently failed, skip reload: $url")
            isLoadingArtwork = false
            loadingArtworkUrl = null
            mediaSession.setMetadata(metadataBuilder.build())
            setBufferingState(false)
            return
        }

        serviceScope.launch(Dispatchers.IO) {
            try {
                Log.d(TAG, "updateMediaSessionMetadata: Loading artwork from URL: $url")
                val bitmap = loadArtworkBitmapUniversal(url)
                
                if (bitmap == null) {
                    Log.e(TAG, "updateMediaSessionMetadata: Failed to decode bitmap from URL: $url")
                    synchronized(failedArtworkAt) { failedArtworkAt[url] = System.currentTimeMillis() }
                    isLoadingArtwork = false
                    loadingArtworkUrl = null
                    withContext(Dispatchers.Main) {
                        setBufferingState(false)
                    }
                    return@launch
                }
                
                currentArtworkBitmap = bitmap
                lastLoadedArtworkUrl = url
                synchronized(failedArtworkAt) { failedArtworkAt.remove(url) }
                isLoadingArtwork = false
                loadingArtworkUrl = null
                
                Log.d(TAG, "updateMediaSessionMetadata: Artwork loaded successfully: ${bitmap.width}x${bitmap.height}")
                
                withContext(Dispatchers.Main) {
                    val updatedMetadata = MediaMetadataCompat.Builder()
                        .putString(MediaMetadataCompat.METADATA_KEY_MEDIA_ID, currentSongId)
                        .putString(MediaMetadataCompat.METADATA_KEY_TITLE, currentTitle)
                        .putString(MediaMetadataCompat.METADATA_KEY_ARTIST, currentArtist)
                        .putString(MediaMetadataCompat.METADATA_KEY_ALBUM, currentAlbum)
                        .putLong(MediaMetadataCompat.METADATA_KEY_DURATION, currentDuration)
                        .putBitmap(MediaMetadataCompat.METADATA_KEY_ALBUM_ART, bitmap)
                        .putString(MediaMetadataCompat.METADATA_KEY_DISPLAY_TITLE, currentTitle)
                        .putString(MediaMetadataCompat.METADATA_KEY_DISPLAY_ICON_URI, url)
                        .apply {
                            if (hasLyrics && !currentLyricsLine.isNullOrEmpty()) {
                                putString(MediaMetadataCompat.METADATA_KEY_DISPLAY_SUBTITLE, currentLyricsLine)
                            }
                        }
                        .build()
                    
                    mediaSession.setMetadata(updatedMetadata)
                    setBufferingState(false)
                    showNotification()
                    
                    val artworkExtras = Bundle().apply {
                        putBoolean("android.media.metadata.ANIMATED", true)
                        putString("android.media.metadata.TRANSITION", "fade")
                    }
                    mediaSession.setExtras(artworkExtras)
                }
            } catch (e: Exception) {
                Log.e(TAG, "updateMediaSessionMetadata: Error loading artwork: ${e.message}", e)
                synchronized(failedArtworkAt) { failedArtworkAt[url] = System.currentTimeMillis() }
                isLoadingArtwork = false
                loadingArtworkUrl = null
                withContext(Dispatchers.Main) {
                    setBufferingState(false)
                }
            }
        }
    }

    /** Универсальный загрузчик обложек с автоопределением схемы: file://, content://, http(s)://, data:, абсолютный путь.
     *  Два правила выживания: HTTP строго с таймаутами (голый openStream
     *  висел вечно на залипшем сервере) и декод сразу в даунсемпле
     *  (полноразмерный decode клал LOS 20–50МБ и шторм GC). */
    private fun loadArtworkBitmapUniversal(url: String): android.graphics.Bitmap? {
        if (url.isBlank()) return null
        val trimmed = url.trim()
        val bytes: ByteArray? = try {
            val uri = android.net.Uri.parse(trimmed)
            val scheme = uri.scheme?.lowercase()
            when (scheme) {
                "file" -> {
                    val path = uri.path
                    if (path != null) {
                        val f = java.io.File(path)
                        if (f.exists()) f.readBytes() else {
                            Log.w(TAG, "File artwork not found: $path")
                            null
                        }
                    } else null
                }
                "content" -> {
                    try {
                        contentResolver.openInputStream(uri)?.use { it.readBytes() }
                    } catch (e: Exception) {
                        Log.w(TAG, "Content artwork read failed for $url: ${e.message}")
                        null
                    }
                }
                "http", "https" -> readHttpBytes(trimmed)
                "data" -> {
                    try {
                        val comma = trimmed.indexOf(',')
                        if (comma != -1) android.util.Base64.decode(
                            trimmed.substring(comma + 1),
                            android.util.Base64.DEFAULT) else null
                    } catch (e: Exception) {
                        Log.w(TAG, "Data URI decode failed: ${e.message}")
                        null
                    }
                }
                null -> {
                    val f = java.io.File(trimmed)
                    if (f.exists()) {
                        try { f.readBytes() } catch (_: Exception) { null }
                    } else {
                        readHttpBytes("https://$trimmed") ?: readHttpBytes(trimmed)
                    }
                }
                else -> {
                    readHttpBytes(trimmed) ?: try {
                        val path = uri.path
                        if (path != null) {
                            val f = java.io.File(path)
                            if (f.exists()) f.readBytes() else null
                        } else null
                    } catch (_: Exception) { null }
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "Universal artwork read failed for $url: ${e.message}")
            null
        }
        if (bytes == null || bytes.isEmpty()) return null
        // Даунсемпл: сначала границы, потом decode сразу в ≤512 —
        // полноразмерный битмап в память не поднимаем вообще.
        return try {
            val bounds = android.graphics.BitmapFactory.Options().apply {
                inJustDecodeBounds = true
            }
            android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
            var sample = 1
            while ((bounds.outWidth / (sample * 2)) >= ARTWORK_MAX_SIZE &&
                (bounds.outHeight / (sample * 2)) >= ARTWORK_MAX_SIZE) {
                sample *= 2
            }
            val opts = android.graphics.BitmapFactory.Options().apply {
                inSampleSize = sample
            }
            android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
        } catch (e: Exception) {
            Log.w(TAG, "Sampled artwork decode failed: ${e.message}")
            null
        }
    }

    /** HTTP-байты строго с таймаутами (connect+read). Пусто/ошибка → null. */
    private fun readHttpBytes(url: String): ByteArray? {
        var conn: java.net.HttpURLConnection? = null
        return try {
            conn = java.net.URL(url).openConnection() as java.net.HttpURLConnection
            conn.connectTimeout = ARTWORK_HTTP_TIMEOUT_MS
            conn.readTimeout = ARTWORK_HTTP_TIMEOUT_MS
            conn.instanceFollowRedirects = true
            conn.connect()
            if (conn.responseCode != java.net.HttpURLConnection.HTTP_OK) {
                Log.w(TAG, "HTTP artwork ${conn.responseCode} for $url")
                null
            } else {
                conn.inputStream.use { it.readBytes() }
            }
        } catch (e: Exception) {
            Log.w(TAG, "HTTP artwork read failed for $url: ${e.message}")
            null
        } finally {
            try { conn?.disconnect() } catch (_: Exception) {}
        }
    }

    private fun updateMediaSessionPlaybackState(isBuffering: Boolean = false) {
        val state = when {
            isBuffering -> PlaybackStateCompat.STATE_BUFFERING
            isPlaying -> PlaybackStateCompat.STATE_PLAYING
            else -> PlaybackStateCompat.STATE_PAUSED
        }

        val position = if (isPlaying) {
            currentPosition + 100
        } else {
            currentPosition
        }

        stateBuilder
            .setState(state, position, if (isPlaying) 1.0f else 0.0f)
            .setBufferedPosition(currentDuration)
            .setActions(
                PlaybackStateCompat.ACTION_PLAY or
                PlaybackStateCompat.ACTION_PAUSE or
                PlaybackStateCompat.ACTION_PLAY_PAUSE or
                PlaybackStateCompat.ACTION_STOP or
                PlaybackStateCompat.ACTION_SKIP_TO_NEXT or
                PlaybackStateCompat.ACTION_SKIP_TO_PREVIOUS or
                PlaybackStateCompat.ACTION_SEEK_TO or
                PlaybackStateCompat.ACTION_PLAY_FROM_MEDIA_ID or
                PlaybackStateCompat.ACTION_PLAY_FROM_SEARCH or
                ACTION_LIKE or
                ACTION_DISLIKE
            )

        val extras = Bundle().apply {
            putBoolean("android.media.session.ANIMATED", true)
            putLong("android.media.session.POSITION_UPDATE_TIME", System.currentTimeMillis())
        }
        stateBuilder.setExtras(extras)

        mediaSession.setPlaybackState(stateBuilder.build())
    }

    fun setBufferingState(buffering: Boolean) {
        updateMediaSessionPlaybackState(isBuffering = buffering)
    }

    private fun updateLikeStatus(liked: Boolean) {
        // Update the playback state to reflect like/dislike
        // The actual like/dislike logic is handled in Flutter via the command channel
        val controller = mediaSession.controller
        val state = controller.playbackState
        if (state != null) {
            val newState = PlaybackStateCompat.Builder(state)
                .setActions(
                    state.actions or ACTION_LIKE or ACTION_DISLIKE
                )
                .build()
            mediaSession.setPlaybackState(newState)
        }
    }

    private fun showNotification() {
        val controller = mediaSession.controller
        val mediaMetadata = controller.metadata
        val description = mediaMetadata?.description

        val subtitleText = if (hasLyrics && !currentLyricsLine.isNullOrEmpty()) {
            currentLyricsLine
        } else {
            description?.subtitle ?: currentArtist
        }

        val builder = NotificationCompat.Builder(this, CHANNEL_ID).apply {
            setContentTitle(description?.title ?: currentTitle)
            setContentText(subtitleText)
            setSubText(description?.description ?: currentAlbum)
            setSmallIcon(R.drawable.ic_stat_music)
            setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            setColor(0xFF1DB954.toInt())
            setColorized(true)

            description?.iconBitmap?.let { bitmap ->
                setLargeIcon(bitmap)
            } ?: currentArtworkBitmap?.let { bitmap ->
                setLargeIcon(bitmap)
            }

            val intent = packageManager.getLaunchIntentForPackage(packageName)
            val pendingIntent = PendingIntent.getActivity(
                this@MusicService, 0, intent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            setContentIntent(pendingIntent)

            addAction(
                NotificationCompat.Action(
                    R.drawable.ic_previous,
                    "Previous",
                    MediaButtonReceiver.buildMediaButtonPendingIntent(
                        this@MusicService,
                        PlaybackStateCompat.ACTION_SKIP_TO_PREVIOUS
                    )
                )
            )

            // Dislike (broken heart) button
            val dislikeIntent = Intent(NotificationActionReceiver.ACTION_DISLIKE).apply {
                setPackage(packageName)
            }
            val dislikePendingIntent = PendingIntent.getBroadcast(
                this@MusicService, 10, dislikeIntent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            addAction(
                NotificationCompat.Action(
                    R.drawable.ic_notification_broken_heart,
                    "Dislike",
                    dislikePendingIntent
                )
            )

            if (isPlaying) {
                addAction(
                    NotificationCompat.Action(
                        R.drawable.ic_pause,
                        "Pause",
                        MediaButtonReceiver.buildMediaButtonPendingIntent(
                            this@MusicService,
                            PlaybackStateCompat.ACTION_PAUSE
                        )
                    )
                )
            } else {
                addAction(
                    NotificationCompat.Action(
                        R.drawable.ic_play,
                        "Play",
                        MediaButtonReceiver.buildMediaButtonPendingIntent(
                            this@MusicService,
                            PlaybackStateCompat.ACTION_PLAY
                        )
                    )
                )
            }
            
            // Like (heart) button
            val likeIntent = Intent(NotificationActionReceiver.ACTION_LIKE).apply {
                setPackage(packageName)
            }
            val likePendingIntent = PendingIntent.getBroadcast(
                this@MusicService, 11, likeIntent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            addAction(
                NotificationCompat.Action(
                    R.drawable.ic_notification_heart,
                    "Like",
                    likePendingIntent
                )
            )
            
            // Next button with custom icon
            addAction(
                NotificationCompat.Action(
                    R.drawable.ic_next,
                    "Next",
                    MediaButtonReceiver.buildMediaButtonPendingIntent(
                        this@MusicService,
                        PlaybackStateCompat.ACTION_SKIP_TO_NEXT
                    )
                )
            )

            setStyle(
                androidx.media.app.NotificationCompat.MediaStyle()
                    .setMediaSession(mediaSession.sessionToken)
                    .setShowActionsInCompactView(0, 2, 4)
                    .setShowCancelButton(true)
                    .setCancelButtonIntent(
                        MediaButtonReceiver.buildMediaButtonPendingIntent(
                            this@MusicService,
                            PlaybackStateCompat.ACTION_STOP
                        )
                    )
            )
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, builder.build(), android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        } else {
            startForeground(NOTIFICATION_ID, builder.build())
        }
    }

    private inner class MediaSessionCallback : MediaSessionCompat.Callback() {
        override fun onPlay() {
            AndroidAutoPlugin.sendCommand("play", null)
            openAppIfFlutterSleeping()
        }

        override fun onPause() {
            AndroidAutoPlugin.sendCommand("pause", null)
        }

        override fun onStop() {
            AndroidAutoPlugin.sendCommand("stop", null)
        }

        override fun onSkipToNext() {
            AndroidAutoPlugin.sendCommand("skipNext", null)
        }

        override fun onSkipToPrevious() {
            AndroidAutoPlugin.sendCommand("skipPrevious", null)
        }

        override fun onSeekTo(pos: Long) {
            AndroidAutoPlugin.sendCommand("seekTo", mapOf("position" to pos))
        }

        override fun onPlayFromMediaId(mediaId: String?, extras: Bundle?) {
            mediaId?.let {
                AndroidAutoPlugin.sendCommand("playFromMediaId", mapOf("mediaId" to it))
                // Холодный старт (Samsung «Воспроизвести музыку» / часы):
                // Flutter ещё не поднят, команда уйдёт в пустоту — открываем
                // приложение, чтобы пользователь/очередь продолжили.
                openAppIfFlutterSleeping()
            }
        }

        override fun onPlayFromSearch(query: String?, extras: Bundle?) {
            val q = query?.trim() ?: ""
            AndroidAutoPlugin.sendCommand("playFromSearch", mapOf("query" to q))
            openAppIfFlutterSleeping()
        }

        // Like/Dislike for lock screen
        override fun onCustomAction(action: String, extras: Bundle?) {
            when (action) {
                "android.media.session.action.LIKE" -> {
                    AndroidAutoPlugin.sendCommand("like", null)
                    updateLikeStatus(true)
                }
                "android.media.session.action.DISLIKE" -> {
                    AndroidAutoPlugin.sendCommand("dislike", null)
                    updateLikeStatus(false)
                }
                else -> super.onCustomAction(action, extras)
            }
        }
    }

    /// Если Flutter не подключён к каналу (процесс поднят только ради
    /// MediaBrowserService), команда play уйдёт в пустоту — открываем app.
    private fun openAppIfFlutterSleeping() {
        if (AndroidAutoPlugin.isFlutterAttached()) return
        try {
            val intent = packageManager.getLaunchIntentForPackage(packageName)
                ?: return
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
        } catch (_: Exception) {}
    }

    fun setRemoteVolume(isRemote: Boolean, currentVolume: Int) {
        if (isRemote) {
            val initialProviderVolume = (currentVolume / 5.0).roundToInt().coerceIn(0, 20)
            upnpExpectedVolume = initialProviderVolume
            volumeProvider = object : VolumeProviderCompat(
                VOLUME_CONTROL_ABSOLUTE, 20, initialProviderVolume
            ) {
                override fun onSetVolumeTo(volume: Int) {
                    upnpExpectedVolume = volume
                    setCurrentVolume(volume)
                    AndroidAutoPlugin.sendCommand("setVolume", mapOf("volume" to volume * 5))
                }

                override fun onAdjustVolume(direction: Int) {
                    if (direction == 0) return
                    upnpExpectedVolume = (upnpExpectedVolume + direction).coerceIn(0, 20)
                    setCurrentVolume(upnpExpectedVolume)
                    AndroidAutoPlugin.sendCommand("setVolume", mapOf("volume" to upnpExpectedVolume * 5))
                }
            }
            mediaSession.setPlaybackToRemote(volumeProvider!!)
            Log.d(TAG, "MediaSession set to remote volume (current=$currentVolume)")
        } else {
            volumeProvider = null
            mediaSession.setPlaybackToLocal(AudioManager.STREAM_MUSIC)
            Log.d(TAG, "MediaSession set to local volume")
        }
    }

    fun updateRemoteVolume(volume: Int) {
        val providerVolume = (volume / 5.0).roundToInt().coerceIn(0, 20)
        upnpExpectedVolume = providerVolume
        volumeProvider?.currentVolume = providerVolume
    }

    fun updateLyrics(lyricsLine: String?) {
        if (lyricsLine == null || lyricsLine == currentLyricsLine) return
        
        currentLyricsLine = lyricsLine
        hasLyrics = true

        updateMediaSessionMetadata()
        showNotification()
        
        Log.d(TAG, "Updated lyrics: $lyricsLine")
    }
    
    fun clearLyrics() {
        currentLyricsLine = null
        hasLyrics = false
        updateMediaSessionMetadata()
        showNotification()
        Log.d(TAG, "Cleared lyrics")
    }

    override fun onDestroy() {
        Log.d(TAG, "MusicService onDestroy")
        instance = null
        super.onDestroy()
        serviceScope.cancel()
        mediaSession.isActive = false
        mediaSession.release()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        Log.d(TAG, "MusicService onTaskRemoved")
        super.onTaskRemoved(rootIntent)
        mediaSession.isActive = false
        stopForeground(android.app.Service.STOP_FOREGROUND_REMOVE)
        stopSelf()
    }
}