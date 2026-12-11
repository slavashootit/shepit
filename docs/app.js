(() => {
  const UK_SAMPLES = {
    raw: [
      {
        app: 'Telegram, повідомлення',
        latency: 'Вставка: 240 мс (Parakeet Ultra)',
        speed: 'Швидкість: 142 сл/хв',
        saved: 'У 3,5 раза швидше за клавіатуру',
        live: 'Привіт надішли будь ласка фінальний монтаж у телеграм…',
        final: "Привіт! Надішли, будь ласка, фінальний монтаж у Telegram і лінк на GitHub до п'ятої вечора."
      },
      {
        app: 'Нотатки, ідеї проєкту',
        latency: 'Вставка: 215 мс (Parakeet Ultra)',
        speed: 'Швидкість: 156 сл/хв',
        saved: 'Зекономлено 18 секунд на одній фразі',
        live: 'Запиши короткий план релізу спочатку перевіряємо звук на AirPods…',
        final: 'Запиши короткий план релізу: спочатку перевіряємо звук на AirPods, потім збираємо образ диска й публікуємо на GitHub.'
      }
    ],
    clean: [
      {
        app: 'Пошта, робочий лист',
        latency: 'Обробка: 490 мс (Чиста думка)',
        speed: 'Прибрано слова-паразити й обмовки',
        saved: 'Готово до відправлення без правок',
        live: 'Ну слухай давай мабуть перенесемо дзвінок не на вівторок а на середу о одинадцятій…',
        final: 'Перенесімо наш дзвінок на середу об 11:00, так ми встигнемо спокійно узгодити всі деталі макета.'
      }
    ],
    en: [
      {
        app: 'Slack, #product-design',
        latency: 'Переклад UA в EN: 520 мс',
        speed: 'Говориш українською, пише англійською',
        saved: 'Природна ділова англійська',
        live: 'Привіт команді я щойно оновив прототип у фігмі подивіться будь ласка…',
        final: 'Hey team, I just updated the Figma prototype. Please take a look before our afternoon sync.'
      }
    ]
  };

  const EN_SAMPLES = {
    raw: [
      {
        app: 'Telegram, message',
        latency: 'Pasted in 240 ms (Parakeet Ultra)',
        speed: 'Speed: 142 wpm',
        saved: '3.5× faster than typing',
        live: 'Hi please send the final edit to Telegram and a GitHub link…',
        final: 'Hi! Please send the final edit to Telegram and a GitHub link by five.'
      },
      {
        app: 'Notes, project ideas',
        latency: 'Pasted in 215 ms (Parakeet Ultra)',
        speed: 'Speed: 156 wpm',
        saved: '18 seconds saved on one phrase',
        live: 'Write down a short release plan first we check the sound on AirPods…',
        final: 'Write down a short release plan: first we check the sound on AirPods, then we build the disk image and publish it on GitHub.'
      }
    ],
    clean: [
      {
        app: 'Mail, work email',
        latency: 'Processed in 490 ms (Clean thought)',
        speed: 'Filler words and slips removed',
        saved: 'Ready to send',
        live: 'Um so let us maybe move the call not Tuesday but Wednesday at eleven…',
        final: 'Let us move our call to Wednesday at 11:00, so we have time to agree on all the layout details.'
      }
    ],
    en: [
      {
        app: 'Slack, #product-design',
        latency: 'Translated UA to EN: 520 ms',
        speed: 'You speak Ukrainian, it types English',
        saved: 'Natural business English',
        live: 'Привіт команді я щойно оновив прототип у фігмі подивіться будь ласка…',
        final: 'Hey team, I just updated the Figma prototype. Please take a look before our afternoon sync.'
      }
    ]
  };

  const UI = {
    uk: {
      samples: UK_SAMPLES,
      offlineRaw: {
        clean: 'Ну слухай давай мабуть перенесемо дзвінок не на вівторок а на середу об одинадцятій',
        en: 'Привіт команді я щойно оновив прототип у фігмі подивіться будь ласка'
      },
      listening: 'Слухаю… Відпусти, щоб вставити',
      recording: 'Запис (16 кГц)…',
      idle: '⌥ Тримати Option',
      offlineLatency: 'Вставка: 240 мс (Parakeet Ultra, офлайн)',
      noCheck: 'Вставлено без онлайн-перевірки',
      localOnly: 'Parakeet Ultra, офлайн',
      later: 'ШІ-обробку доробить, коли з’явиться мережа',
      marked: 'В історії позначка «офлайн»',
      noAI: 'Вставлено без ШІ-обробки',
      done: '✓ Вставлено',
      copied: 'Скопійовано'
    },
    en: {
      samples: EN_SAMPLES,
      offlineRaw: {
        clean: 'Um so let us maybe move the call not Tuesday but Wednesday at eleven',
        en: 'Привіт команді я щойно оновив прототип у фігмі подивіться будь ласка'
      },
      listening: 'Listening… Release to paste',
      recording: 'Recording (16 kHz)…',
      idle: '⌥ Hold Option',
      offlineLatency: 'Pasted in 240 ms (Parakeet Ultra, offline)',
      noCheck: 'Pasted without the online check',
      localOnly: 'Parakeet Ultra, offline',
      later: 'AI processing will run once you are back online',
      marked: 'Marked “offline” in History',
      noAI: 'Pasted without AI processing',
      done: '✓ Pasted',
      copied: 'Copied'
    }
  };

  const T = UI[document.documentElement.lang] || UI.uk;
  const SAMPLES = T.samples;
  // Offline demo: what the real app inserts when the network is gone — the local text, never the AI version
  const OFFLINE_RAW = T.offlineRaw;

  let currentMode = 'raw';
  let offline = false;
  let noteTimer = null;
  let sampleIdx = 0;
  let isRecording = false;
  let rafId = null;
  let startTs = 0;

  const hudBar = document.getElementById('hud-bar');
  const pttBtn = document.getElementById('ptt-btn');
  const timerEl = document.getElementById('hud-timer');
  const demoText = document.getElementById('demo-text');
  const demoApp = document.getElementById('demo-app-name');
  const demoLatency = document.getElementById('demo-latency');
  const demoSpeed = document.getElementById('demo-speed');
  const demoSaved = document.getElementById('demo-saved');
  const bars = Array.from(document.querySelectorAll('#waveform span'));
  const hudNote = document.getElementById('hud-note');
  const netToggle = document.getElementById('net-toggle');

  function showNote(text, tone) {
    if (!hudNote) return;
    clearTimeout(noteTimer);
    hudNote.textContent = text;
    hudNote.dataset.tone = tone;
    hudNote.dataset.show = 'true';
    noteTimer = setTimeout(() => { hudNote.dataset.show = 'false'; }, tone === 'done' ? 900 : 2200);
  }

  function currentSample() {
    const list = SAMPLES[currentMode] || SAMPLES.raw;
    return list[sampleIdx % list.length];
  }

  function applySample(sample) {
    if (!sample) return;
    demoApp.textContent = sample.app;
    demoLatency.textContent = sample.latency;
    demoText.textContent = sample.final;
    demoSpeed.textContent = sample.speed;
    demoSaved.textContent = sample.saved;
  }

  function resetBars() {
    bars.forEach((bar, idx) => {
      const idle = 0.18 + ((idx * 7) % 5) * 0.04;
      bar.style.transform = `scaleY(${idle.toFixed(2)})`;
    });
  }

  function animateRecording(now) {
    if (!isRecording) return;
    const elapsed = (now - startTs) / 1000;
    const secs = Math.floor(elapsed);
    const tenths = Math.floor((elapsed - secs) * 10);
    timerEl.textContent = `0:0${Math.min(9, secs)}.${tenths}`;

    const sample = currentSample();
    const words = sample.live.split(' ');
    const shownCount = Math.max(2, Math.min(words.length, Math.floor(elapsed * 4.5) + 2));
    demoText.textContent = words.slice(0, shownCount).join(' ');

    let sum = 0;
    bars.forEach((bar, i) => {
      const wave = Math.sin(now * 0.011 + i * 0.65) * 0.35 + Math.cos(now * 0.019 - i * 0.4) * 0.25;
      const scale = Math.max(0.18, Math.min(1, 0.48 + wave));
      sum += scale;
      bar.style.transform = `scaleY(${scale.toFixed(2)})`;
    });
    // Edge glow breathes with the (simulated) loudness
    const level = Math.max(0, Math.min(1, (sum / bars.length - 0.3) * 1.8));
    hudBar.style.setProperty('--level', level.toFixed(2));

    rafId = requestAnimationFrame(animateRecording);
  }

  function startDemoRecording() {
    if (isRecording) return;
    isRecording = true;
    startTs = performance.now();
    hudBar.dataset.recording = 'true';
    pttBtn.dataset.active = 'true';
    pttBtn.querySelector('span').textContent = T.listening;
    demoLatency.textContent = T.recording;
    rafId = requestAnimationFrame(animateRecording);
  }

  function stopDemoRecording() {
    if (!isRecording) return;
    isRecording = false;
    if (rafId) cancelAnimationFrame(rafId);
    hudBar.dataset.recording = 'false';
    pttBtn.dataset.active = 'false';
    pttBtn.querySelector('span').textContent = T.idle;
    timerEl.textContent = '0:00.0';
    hudBar.style.setProperty('--level', '0');
    resetBars();

    const sample = currentSample();
    applySample(sample);
    if (offline) {
      if (currentMode === 'raw') {
        demoLatency.textContent = T.offlineLatency;
        showNote(T.noCheck, 'neutral');
      } else {
        demoText.textContent = OFFLINE_RAW[currentMode] || sample.final;
        demoLatency.textContent = T.localOnly;
        demoSpeed.textContent = T.later;
        demoSaved.textContent = T.marked;
        showNote(T.noAI, 'neutral');
      }
    } else {
      showNote(T.done, 'done');
    }
    sampleIdx += 1;
  }

  resetBars();

  if (pttBtn) {
    pttBtn.addEventListener('pointerdown', (e) => {
      e.preventDefault();
      startDemoRecording();
    });
    window.addEventListener('pointerup', stopDemoRecording);
    window.addEventListener('pointercancel', stopDemoRecording);
  }

  window.addEventListener('keydown', (e) => {
    if (e.key === 'Alt' && !e.metaKey && !e.ctrlKey && !e.repeat) {
      startDemoRecording();
    } else if (isRecording && e.key !== 'Alt') {
      stopDemoRecording();
    }
  });

  window.addEventListener('keyup', (e) => {
    if (e.key === 'Alt') {
      stopDemoRecording();
    }
  });

  window.addEventListener('blur', stopDemoRecording);

  if (netToggle) {
    netToggle.addEventListener('click', () => {
      offline = !offline;
      netToggle.setAttribute('aria-pressed', String(offline));
      hudBar.dataset.offline = String(offline);
    });
  }

  const hudMode = document.getElementById('hud-mode');

  document.querySelectorAll('[data-demo-mode]').forEach((btn) => {
    btn.addEventListener('click', () => {
      currentMode = btn.dataset.demoMode;
      sampleIdx = 0;
      document.querySelectorAll('[data-demo-mode]').forEach((b) => {
        b.setAttribute('aria-selected', String(b === btn));
      });
      if (hudMode) hudMode.textContent = btn.textContent.trim();
      applySample(currentSample());
    });
  });

  // Interface tour: tabs with arrow-key navigation (roving tabindex)
  const tourTabs = Array.from(document.querySelectorAll('[data-tour]'));
  function selectTour(tab, focus) {
    tourTabs.forEach((t) => {
      const on = t === tab;
      t.setAttribute('aria-selected', String(on));
      t.tabIndex = on ? 0 : -1;
      const pane = document.getElementById(`pane-${t.dataset.tour}`);
      if (pane) pane.hidden = !on;
    });
    if (focus) tab.focus();
  }
  tourTabs.forEach((tab, i) => {
    tab.tabIndex = tab.getAttribute('aria-selected') === 'true' ? 0 : -1;
    tab.addEventListener('click', () => selectTour(tab, false));
    tab.addEventListener('keydown', (e) => {
      const step = { ArrowDown: 1, ArrowRight: 1, ArrowUp: -1, ArrowLeft: -1 }[e.key];
      if (!step) return;
      e.preventDefault();
      selectTour(tourTabs[(i + step + tourTabs.length) % tourTabs.length], true);
    });
  });

  // Screenshot theme switch (dark / light, both rendered by the app)
  const shot = document.getElementById('shot-home');
  document.querySelectorAll('[data-shot-theme]').forEach((btn) => {
    btn.addEventListener('click', () => {
      if (!shot) return;
      shot.src = shot.dataset[btn.dataset.shotTheme];
      document.querySelectorAll('[data-shot-theme]').forEach((b) => {
        b.setAttribute('aria-pressed', String(b === btn));
      });
    });
  });

  document.querySelectorAll('[data-copy]').forEach((btn) => {
    btn.addEventListener('click', async () => {
      const targetId = btn.dataset.copy;
      const codeEl = document.getElementById(targetId);
      if (!codeEl) return;
      try {
        await navigator.clipboard.writeText(codeEl.textContent.trim());
        const prev = btn.textContent;
        btn.textContent = T.copied;
        setTimeout(() => {
          btn.textContent = prev;
        }, 1600);
      } catch {}
    });
  });
})();
