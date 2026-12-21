/*
 * Abratel 66: "Recordings" tab (next to History). List of the call recordings and a player inside the app:
 * play / pause, progress (drag to seek), time and speed 1x / 1,5x / 2x / 2,5x. Long press: share or delete.
 * Played with the Android MediaPlayer (WAV, and the older files when the phone can read them); a file that can't
 * be played shows a message instead of a wrong length.
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */
package org.linphone.ui.main.recordings

import android.content.ActivityNotFoundException
import android.content.Intent
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.LayoutInflater
import android.view.View
import android.view.ViewGroup
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.PopupMenu
import android.widget.SeekBar
import android.widget.TextView
import androidx.annotation.UiThread
import androidx.core.content.FileProvider
import androidx.lifecycle.ViewModelProvider
import androidx.recyclerview.widget.LinearLayoutManager
import androidx.recyclerview.widget.RecyclerView
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import java.io.File
import java.util.Locale
import org.linphone.R
import org.linphone.core.tools.Log
import org.linphone.databinding.AbratelRecordingsFragmentBinding
import org.linphone.ui.main.fragment.AbstractMainFragment
import org.linphone.utils.FileUtils

@UiThread
class AbratelRecordingsFragment : AbstractMainFragment() {
    companion object {
        private const val TAG = "[Abratel Recordings Fragment]"

        // Speeds offered by the player (label as shown, always with a comma, like the Windows app)
        private val SPEEDS = listOf(1.0f to "1x", 1.5f to "1,5x", 2.0f to "2x", 2.5f to "2,5x")

        private const val PROGRESS_INTERVAL_MS = 200L

        fun formatTime(ms: Long): String {
            if (ms <= 0L) return "00:00"
            val totalSeconds = ms / 1000
            val hours = totalSeconds / 3600
            val minutes = (totalSeconds % 3600) / 60
            val seconds = totalSeconds % 60
            return if (hours > 0) {
                String.format(Locale.ROOT, "%d:%02d:%02d", hours, minutes, seconds)
            } else {
                String.format(Locale.ROOT, "%02d:%02d", minutes, seconds)
            }
        }
    }

    private lateinit var binding: AbratelRecordingsFragmentBinding

    private lateinit var viewModel: AbratelRecordingsViewModel

    private val adapter = RecordingsAdapter()

    private var player: MediaPlayer? = null
    private var playerReady = false
    private var selected: AbratelRecordingsViewModel.Recording? = null
    private var speed = 1.0f
    private var userSeeking = false

    private val handler = Handler(Looper.getMainLooper())
    private val progressRunnable = object : Runnable {
        override fun run() {
            updateProgress()
            if (isPlaying()) handler.postDelayed(this, PROGRESS_INTERVAL_MS)
        }
    }

    override fun onDefaultAccountChanged() { }

    override fun onSlidingPaneClosed() { }

    override fun onCreateView(
        inflater: LayoutInflater,
        container: ViewGroup?,
        savedInstanceState: Bundle?
    ): View {
        binding = AbratelRecordingsFragmentBinding.inflate(layoutInflater)
        return binding.root
    }

    override fun onViewCreated(view: View, savedInstanceState: Bundle?) {
        super.onViewCreated(view, savedInstanceState)

        viewModel = ViewModelProvider(this)[AbratelRecordingsViewModel::class.java]
        binding.lifecycleOwner = viewLifecycleOwner
        binding.viewModel = viewModel
        observeToastEvents(viewModel)

        binding.abratelRecordingsList.layoutManager = LinearLayoutManager(requireContext())
        binding.abratelRecordingsList.adapter = adapter

        viewModel.recordings.observe(viewLifecycleOwner) { list ->
            adapter.submit(list)
            binding.abratelRecordingsEmpty.visibility = if (list.isEmpty()) View.VISIBLE else View.GONE
            val current = selected
            if (current != null && list.none { it.path == current.path }) closePlayer()
        }

        buildSpeedButtons()
        binding.abratelPlayerPlayPause.setOnClickListener { togglePlay() }
        binding.abratelPlayerSeek.setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
            override fun onProgressChanged(seekBar: SeekBar?, progress: Int, fromUser: Boolean) {
                if (fromUser) showTime(progress.toLong())
            }

            override fun onStartTrackingTouch(seekBar: SeekBar?) {
                userSeeking = true
            }

            override fun onStopTrackingTouch(seekBar: SeekBar?) {
                userSeeking = false
                val p = player
                if (p != null && playerReady) {
                    try {
                        p.seekTo(seekBar?.progress ?: 0)
                    } catch (e: Exception) {
                        Log.w("$TAG Seek failed: $e")
                    }
                }
                updateProgress()
            }
        })

        // AbstractMainFragment related
        viewModel.title.value = getString(R.string.abratel_bottom_navigation_recordings_label)
        setViewModel(viewModel)
        abratelInitViews(binding.bottomNavBar, R.id.abratelRecordingsFragment)
    }

    override fun onResume() {
        super.onResume()
        viewModel.refresh()
    }

    override fun onPause() {
        // Never keeps playing in the background
        pause()
        super.onPause()
    }

    override fun onDestroyView() {
        releasePlayer()
        super.onDestroyView()
    }

    private fun buildSpeedButtons() {
        val row = binding.abratelPlayerSpeeds
        row.removeAllViews()
        val density = resources.displayMetrics.density
        for ((value, label) in SPEEDS) {
            val chip = TextView(requireContext())
            chip.text = label
            chip.tag = value
            chip.gravity = Gravity.CENTER
            chip.textSize = 14f
            chip.minWidth = (56 * density).toInt()
            chip.setPadding((12 * density).toInt(), (6 * density).toInt(), (12 * density).toInt(), (6 * density).toInt())
            chip.setBackgroundResource(R.drawable.abratel_speed_chip_background)
            chip.contentDescription = getString(R.string.abratel_recording_speed, label)
            val params = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            params.marginStart = (4 * density).toInt()
            params.marginEnd = (4 * density).toInt()
            chip.layoutParams = params
            chip.setOnClickListener { setSpeed(value) }
            row.addView(chip)
        }
        refreshSpeedButtons()
    }

    private fun refreshSpeedButtons() {
        val row = binding.abratelPlayerSpeeds
        val on = resolveColor(R.attr.color_on_main)
        val off = resolveColor(R.attr.color_main2_700)
        for (i in 0 until row.childCount) {
            val chip = row.getChildAt(i) as? TextView ?: continue
            val chosen = (chip.tag as? Float) == speed
            chip.isSelected = chosen
            chip.setTextColor(if (chosen) on else off)
        }
    }

    private fun resolveColor(attr: Int): Int {
        val value = android.util.TypedValue()
        requireContext().theme.resolveAttribute(attr, value, true)
        return value.data
    }

    private fun isPlaying(): Boolean {
        val p = player ?: return false
        if (!playerReady) return false
        return try {
            p.isPlaying
        } catch (e: Exception) {
            false
        }
    }

    private fun setSpeed(value: Float) {
        speed = value
        refreshSpeedButtons()
        val p = player ?: return
        // Changing the speed of a paused MediaPlayer would start it: applied now only while playing
        if (isPlaying()) applySpeed(p)
    }

    private fun applySpeed(p: MediaPlayer) {
        try {
            p.playbackParams = p.playbackParams.setSpeed(speed)
        } catch (e: Exception) {
            Log.w("$TAG Speed [$speed] not applied: $e")
        }
    }

    private fun open(recording: AbratelRecordingsViewModel.Recording, autoPlay: Boolean) {
        releasePlayer()
        selected = recording
        adapter.notifyDataSetChanged()
        binding.abratelPlayer.visibility = View.VISIBLE
        binding.abratelPlayerTitle.text = listOf(recording.title, recording.whenText).filter { it.isNotEmpty() }.joinToString(" · ")
        binding.abratelPlayerError.visibility = View.GONE
        binding.abratelPlayerSeek.progress = 0
        binding.abratelPlayerSeek.max = recording.durationMs.toInt().coerceAtLeast(1)
        showTime(0)
        setPlayIcon(false)

        val p = MediaPlayer()
        player = p
        try {
            p.setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
            )
            p.setDataSource(recording.path)
            p.setOnCompletionListener {
                setPlayIcon(false)
                handler.removeCallbacks(progressRunnable)
                binding.abratelPlayerSeek.progress = binding.abratelPlayerSeek.max
                showTime(binding.abratelPlayerSeek.max.toLong())
            }
            p.setOnErrorListener { _, what, extra ->
                Log.w("$TAG Player error [$what/$extra] for [${recording.fileName}]")
                showUnplayable()
                true
            }
            p.prepare()
            playerReady = true
            val duration = p.duration
            if (duration > 0) binding.abratelPlayerSeek.max = duration
            showTime(0)
            Log.i("$TAG Recording [${recording.fileName}] opened, [${duration}] ms")
            if (autoPlay) play()
        } catch (e: Exception) {
            Log.w("$TAG Recording [${recording.fileName}] can't be played: ${e.javaClass.simpleName}")
            showUnplayable()
        }
    }

    private fun showUnplayable() {
        releasePlayer()
        binding.abratelPlayerError.visibility = View.VISIBLE
        setPlayIcon(false)
    }

    private fun togglePlay() {
        val current = selected ?: return
        val p = player
        if (p == null || !playerReady) {
            open(current, true)
            return
        }
        if (isPlaying()) pause() else play()
    }

    private fun play() {
        val p = player ?: return
        if (!playerReady) return
        try {
            // Played to the end: starts again from the beginning
            if (p.duration > 0 && p.currentPosition >= p.duration - 100) p.seekTo(0)
            p.start()
            applySpeed(p)
            setPlayIcon(true)
            handler.removeCallbacks(progressRunnable)
            handler.post(progressRunnable)
        } catch (e: Exception) {
            Log.w("$TAG Play failed: $e")
            showUnplayable()
        }
    }

    private fun pause() {
        val p = player ?: return
        try {
            if (isPlaying()) p.pause()
        } catch (e: Exception) {
            Log.w("$TAG Pause failed: $e")
        }
        handler.removeCallbacks(progressRunnable)
        if (::binding.isInitialized) setPlayIcon(false)
    }

    private fun updateProgress() {
        val p = player ?: return
        if (!playerReady || userSeeking) return
        try {
            val position = p.currentPosition
            binding.abratelPlayerSeek.progress = position
            showTime(position.toLong())
        } catch (e: Exception) {
            Log.w("$TAG Progress not read: $e")
        }
    }

    private fun showTime(positionMs: Long) {
        val total = binding.abratelPlayerSeek.max.toLong()
        binding.abratelPlayerTime.text = "${formatTime(positionMs)} / ${formatTime(if (total > 1) total else 0)}"
    }

    private fun setPlayIcon(playing: Boolean) {
        binding.abratelPlayerPlayPause.setImageResource(if (playing) R.drawable.pause else R.drawable.play)
        binding.abratelPlayerPlayPause.contentDescription =
            getString(if (playing) R.string.abratel_recording_pause else R.string.abratel_recording_play)
        adapter.notifyDataSetChanged()
    }

    private fun releasePlayer() {
        handler.removeCallbacks(progressRunnable)
        playerReady = false
        val p = player ?: return
        player = null
        try {
            p.reset()
            p.release()
        } catch (e: Exception) {
            Log.w("$TAG Release failed: $e")
        }
    }

    private fun closePlayer() {
        releasePlayer()
        selected = null
        adapter.notifyDataSetChanged()
        binding.abratelPlayer.visibility = View.GONE
    }

    private fun showMenu(anchor: View, recording: AbratelRecordingsViewModel.Recording) {
        val menu = PopupMenu(requireContext(), anchor, Gravity.END)
        menu.menu.add(0, 1, 0, R.string.abratel_recording_share)
        menu.menu.add(0, 2, 1, R.string.abratel_recording_delete)
        menu.setOnMenuItemClickListener { item ->
            when (item.itemId) {
                1 -> share(recording)
                2 -> confirmDelete(recording)
            }
            true
        }
        menu.show()
    }

    private fun confirmDelete(recording: AbratelRecordingsViewModel.Recording) {
        MaterialAlertDialogBuilder(requireContext())
            .setTitle(R.string.abratel_recording_delete_title)
            .setMessage(listOf(recording.title, recording.whenText).filter { it.isNotEmpty() }.joinToString(" · "))
            .setNegativeButton(R.string.abratel_support_cancel, null)
            .setPositiveButton(R.string.abratel_recording_delete) { _, _ ->
                if (selected?.path == recording.path) closePlayer()
                viewModel.delete(recording)
            }
            .show()
    }

    private fun share(recording: AbratelRecordingsViewModel.Recording) {
        try {
            val uri = FileProvider.getUriForFile(requireContext(), getString(R.string.file_provider), File(recording.path))
            val intent = Intent(Intent.ACTION_SEND).apply {
                putExtra(Intent.EXTRA_STREAM, uri)
                putExtra(Intent.EXTRA_SUBJECT, recording.fileName)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                type = FileUtils.getMimeTypeFromExtension(FileUtils.getExtensionFromFileName(recording.fileName))
            }
            startActivity(Intent.createChooser(intent, null))
        } catch (anfe: ActivityNotFoundException) {
            Log.e("$TAG No app to share the recording: $anfe")
        } catch (e: Exception) {
            Log.e("$TAG Can't share the recording: $e")
        }
    }

    private inner class RecordingsAdapter : RecyclerView.Adapter<RecordingsAdapter.Holder>() {
        private var items: List<AbratelRecordingsViewModel.Recording> = emptyList()

        inner class Holder(view: View) : RecyclerView.ViewHolder(view) {
            val icon: ImageView = view.findViewById(R.id.abratel_recording_icon)
            val title: TextView = view.findViewById(R.id.abratel_recording_title)
            val subtitle: TextView = view.findViewById(R.id.abratel_recording_subtitle)
            val duration: TextView = view.findViewById(R.id.abratel_recording_duration)
        }

        fun submit(list: List<AbratelRecordingsViewModel.Recording>) {
            items = list
            notifyDataSetChanged()
        }

        override fun onCreateViewHolder(parent: ViewGroup, viewType: Int): Holder {
            val view = LayoutInflater.from(parent.context).inflate(R.layout.abratel_recording_cell, parent, false)
            return Holder(view)
        }

        override fun getItemCount(): Int = items.size

        override fun onBindViewHolder(holder: Holder, position: Int) {
            val item = items[position]
            holder.title.text = item.title.ifEmpty { item.whenText }
            holder.subtitle.text = item.whenText
            holder.subtitle.visibility = if (item.title.isEmpty()) View.GONE else View.VISIBLE
            holder.duration.text = if (item.durationMs > 0) formatTime(item.durationMs) else "--:--"
            val isSelected = selected?.path == item.path
            holder.itemView.isSelected = isSelected
            holder.icon.setImageResource(if (isSelected && isPlaying()) R.drawable.pause else R.drawable.play)
            holder.itemView.setOnClickListener {
                if (selected?.path == item.path) togglePlay() else open(item, true)
            }
            holder.itemView.setOnLongClickListener {
                showMenu(it, item)
                true
            }
        }
    }
}
