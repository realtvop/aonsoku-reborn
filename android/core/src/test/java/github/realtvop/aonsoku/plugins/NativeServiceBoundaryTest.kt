package github.realtvop.aonsoku.plugins

import github.realtvop.aonsoku.plugins.audio.AudioCacheService
import github.realtvop.aonsoku.plugins.audio.AudioService
import github.realtvop.aonsoku.plugins.bridge.AuthenticationService
import github.realtvop.aonsoku.plugins.data.LibraryService
import github.realtvop.aonsoku.plugins.preferences.PreferencesService
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Test
import org.mockito.Mockito.mock

class NativeServiceBoundaryTest {
    @Test
    fun appServicesReplacesOnlyTheAudioServiceThatWasDestroyed() {
        val services = AppServices(
            mock(AuthenticationService::class.java),
            mock(PreferencesService::class.java),
            mock(LibraryService::class.java),
            mock(AudioCacheService::class.java),
        )
        val firstAudio = mock(AudioService::class.java)
        val secondAudio = mock(AudioService::class.java)

        services.registerAudioService(firstAudio)
        services.registerAudioService(secondAudio)

        services.unregisterAudioService(firstAudio)

        assertSame(secondAudio, services.audioService())

        services.unregisterAudioService(secondAudio)
        assertEquals(null, services.audioService())
    }
}
