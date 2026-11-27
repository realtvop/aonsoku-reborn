package github.realtvop.aonsoku.plugins

import github.realtvop.aonsoku.plugins.audio.AudioCacheService
import github.realtvop.aonsoku.plugins.audio.AudioService
import github.realtvop.aonsoku.plugins.bridge.AuthenticationService
import github.realtvop.aonsoku.plugins.coordination.CoordinationService
import github.realtvop.aonsoku.plugins.data.LibraryService
import github.realtvop.aonsoku.plugins.preferences.PreferencesService
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Test
import org.mockito.Mockito.mock

class NativeServiceBoundaryTest {
    @Test
    fun appServicesReplacesOnlyTheServiceThatWasDestroyed() {
        val services = AppServices(
            mock(AuthenticationService::class.java),
            mock(PreferencesService::class.java),
            mock(LibraryService::class.java),
            mock(AudioCacheService::class.java),
        )
        val firstAudio = mock(AudioService::class.java)
        val secondAudio = mock(AudioService::class.java)
        val firstCoordination = mock(CoordinationService::class.java)
        val secondCoordination = mock(CoordinationService::class.java)

        services.registerAudioService(firstAudio)
        services.registerCoordinationService(firstCoordination)
        services.registerAudioService(secondAudio)
        services.registerCoordinationService(secondCoordination)

        services.unregisterAudioService(firstAudio)
        services.unregisterCoordinationService(firstCoordination)

        assertSame(secondAudio, services.audioService())
        assertSame(secondCoordination, services.coordinationService())

        services.unregisterAudioService(secondAudio)
        services.unregisterCoordinationService(secondCoordination)
        assertEquals(null, services.audioService())
        assertEquals(null, services.coordinationService())
    }
}
