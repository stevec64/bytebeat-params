/**
 * ByteBeat Params Dashboard - Client
 *
 * WebSocket connection, 3D surface visualization, audio playback, parameter control
 */

// ============================================================================
// State
// ============================================================================

let ws = null;
let results = null;         // Full results data
let selectedIdx = -1;       // Currently selected parameterization
let audioCtx = null;        // Web Audio context
let isPlaying = false;

// ============================================================================
// WebSocket
// ============================================================================

function connect() {
    const protocol = location.protocol === 'https:' ? 'wss:' : 'ws:';
    ws = new WebSocket(`${protocol}//${location.host}`);

    ws.onopen = () => {
        document.getElementById('status').textContent = 'Connected';
        document.getElementById('status').className = 'status connected';
    };

    ws.onclose = () => {
        document.getElementById('status').textContent = 'Disconnected';
        document.getElementById('status').className = 'status';
        setTimeout(connect, 2000);
    };

    ws.onmessage = (event) => {
        try {
            const msg = JSON.parse(event.data);
            if (msg.type === 'results') {
                onResults(msg.data);
            } else if (msg.type === 'state') {
                onState(msg.data);
            }
        } catch (err) {
            console.error('Message parse error:', err);
        }
    };
}

// ============================================================================
// Results Display
// ============================================================================

function onResults(data) {
    results = data;
    const list = document.getElementById('results-list');

    if (!data.parameterizations || data.parameterizations.length === 0) {
        list.innerHTML = '<div style="color:#484f58; font-size:13px; padding:8px;">No results found</div>';
        return;
    }

    list.innerHTML = data.parameterizations.map((p, i) => `
        <div class="result-item ${i === selectedIdx ? 'selected' : ''}"
             onclick="selectResult(${i})" data-idx="${i}">
            <span class="rank">#${p.rank}</span>
            <span class="score">${p.scores.combined.toFixed(3)}</span>
            <div class="expr">${escapeHtml(p.expression)}</div>
        </div>
    `).join('');

    // Auto-select first if none selected
    if (selectedIdx < 0 && data.parameterizations.length > 0) {
        selectResult(0);
    }
}

function selectResult(idx) {
    if (!results || !results.parameterizations) return;
    selectedIdx = idx;
    const p = results.parameterizations[idx];

    // Update selection UI
    document.querySelectorAll('.result-item').forEach((el, i) => {
        el.classList.toggle('selected', i === idx);
    });

    // Update sliders
    const sliderSection = document.getElementById('slider-section');
    const scoresSection = document.getElementById('scores-section');
    sliderSection.style.display = 'block';
    scoresSection.style.display = 'block';

    const paramA = p.params.a;
    const paramB = p.params.b;

    const sliderA = document.getElementById('slider-a');
    sliderA.min = paramA ? paramA.min : 0;
    sliderA.max = paramA ? paramA.max : 31;
    sliderA.value = paramA ? paramA.original : 0;
    document.getElementById('val-a').textContent = sliderA.value;

    const sliderB = document.getElementById('slider-b');
    if (paramB) {
        sliderB.min = paramB.min;
        sliderB.max = paramB.max;
        sliderB.value = paramB.original;
        sliderB.parentElement.parentElement.style.display = 'block';
    } else {
        sliderB.parentElement.parentElement.style.display = 'none';
    }
    document.getElementById('val-b').textContent = sliderB.value;

    // Update scores
    const s = p.scores;
    document.getElementById('score-smooth').textContent = s.smoothness.toFixed(4);
    document.getElementById('score-var').textContent = s.variance.toFixed(2);
    document.getElementById('score-neural').textContent = s.meanNeural.toFixed(3);
    document.getElementById('score-pass').textContent = (s.passFraction * 100).toFixed(0) + '%';
    document.getElementById('score-cliff').textContent = s.maxCliff.toFixed(1);
    document.getElementById('score-combined').textContent = s.combined.toFixed(4);

    // Enable play button
    document.getElementById('play-btn').disabled = false;
    document.getElementById('audio-info').textContent = p.expression;

    // Render surface
    if (p.qualityGrid) {
        renderSurface(p);
    }
}

// ============================================================================
// 3D Surface Rendering (Canvas 2D isometric projection)
// ============================================================================

function renderSurface(p) {
    const canvas = document.getElementById('surface-canvas');
    const container = document.getElementById('surface-container');
    const placeholder = document.getElementById('surface-placeholder');

    if (!p.qualityGrid || !p.qualityGrid.heights) {
        placeholder.style.display = 'flex';
        return;
    }
    placeholder.style.display = 'none';

    const rect = container.getBoundingClientRect();
    canvas.width = rect.width * devicePixelRatio;
    canvas.height = rect.height * devicePixelRatio;
    canvas.style.width = rect.width + 'px';
    canvas.style.height = rect.height + 'px';

    const ctx = canvas.getContext('2d');
    ctx.scale(devicePixelRatio, devicePixelRatio);
    ctx.clearRect(0, 0, rect.width, rect.height);

    const grid = p.qualityGrid;
    const rows = grid.heights.length;
    const cols = grid.heights[0] ? grid.heights[0].length : 0;
    if (rows === 0 || cols === 0) return;

    // Isometric projection parameters
    const centerX = rect.width / 2;
    const centerY = rect.height * 0.55;
    const scaleX = Math.min(rect.width * 0.35, 300) / Math.max(rows, cols);
    const scaleY = scaleX * 0.5;
    const heightScale = rect.height * 0.25;

    // Get current slider values for crosshair
    const sliderA = document.getElementById('slider-a');
    const sliderB = document.getElementById('slider-b');
    const curA = parseInt(sliderA.value);
    const curB = parseInt(sliderB.value);

    // Map param values to grid indices
    const rangeA = grid.rangeA;
    const rangeB = grid.rangeB;
    const crossI = rows > 1 ? Math.round((curA - rangeA[0]) / (rangeA[1] - rangeA[0]) * (rows - 1)) : 0;
    const crossJ = cols > 1 ? Math.round((curB - rangeB[0]) / (rangeB[1] - rangeB[0]) * (cols - 1)) : 0;

    function project(i, j, h) {
        const x = centerX + (j - cols / 2) * scaleX * 0.87 - (i - rows / 2) * scaleX * 0.87;
        const y = centerY + (j - cols / 2) * scaleY * 0.5 + (i - rows / 2) * scaleY * 0.5 - h * heightScale;
        return [x, y];
    }

    function qualityColor(v) {
        // Red (low) -> Yellow (mid) -> Green (high)
        v = Math.max(0, Math.min(1, v));
        if (v < 0.5) {
            const t = v * 2;
            const r = Math.round(220 - t * 100);
            const g = Math.round(50 + t * 150);
            return `rgb(${r},${g},30)`;
        } else {
            const t = (v - 0.5) * 2;
            const r = Math.round(120 - t * 80);
            const g = Math.round(200 + t * 55);
            return `rgb(${r},${g},${Math.round(30 + t * 30)})`;
        }
    }

    // Draw grid from back to front (painter's algorithm)
    for (let i = 0; i < rows - 1; i++) {
        for (let j = 0; j < cols - 1; j++) {
            const h00 = grid.heights[i][j];
            const h10 = grid.heights[i + 1][j];
            const h01 = grid.heights[i][j + 1];
            const h11 = grid.heights[i + 1][j + 1];

            const avgH = (h00 + h10 + h01 + h11) / 4;

            const [x0, y0] = project(i, j, h00);
            const [x1, y1] = project(i + 1, j, h10);
            const [x2, y2] = project(i + 1, j + 1, h11);
            const [x3, y3] = project(i, j + 1, h01);

            ctx.beginPath();
            ctx.moveTo(x0, y0);
            ctx.lineTo(x1, y1);
            ctx.lineTo(x2, y2);
            ctx.lineTo(x3, y3);
            ctx.closePath();

            const isCross = (i === crossI || i === crossI - 1) && (j === crossJ || j === crossJ - 1);
            ctx.fillStyle = isCross ? '#58a6ff44' : qualityColor(avgH);
            ctx.fill();

            ctx.strokeStyle = '#30363d';
            ctx.lineWidth = 0.5;
            ctx.stroke();
        }
    }

    // Crosshair marker
    const ci = Math.max(0, Math.min(rows - 1, crossI));
    const cj = Math.max(0, Math.min(cols - 1, crossJ));
    const ch = grid.heights[ci] ? grid.heights[ci][cj] || 0 : 0;
    const [cx, cy] = project(ci, cj, ch);

    ctx.beginPath();
    ctx.arc(cx, cy, 6, 0, Math.PI * 2);
    ctx.fillStyle = '#58a6ff';
    ctx.fill();
    ctx.strokeStyle = '#fff';
    ctx.lineWidth = 2;
    ctx.stroke();

    // Axis labels
    ctx.font = '12px Segoe UI, sans-serif';
    ctx.fillStyle = '#8b949e';
    const [axLabel] = project(rows, cols / 2, 0);
    ctx.fillText(`a [${rangeA[0]}-${rangeA[1]}]`, axLabel - 30, centerY + rows * scaleY * 0.3 + 20);
    if (cols > 1) {
        const [bxLabel] = project(rows / 2, cols, 0);
        ctx.fillText(`b [${rangeB[0]}-${rangeB[1]}]`, bxLabel + 10, centerY + cols * scaleY * 0.3 + 20);
    }

    // Quality label
    ctx.fillText('Quality', centerX - 20, 20);

    // Show current point value
    const neuralBadge = document.getElementById('neural-badge');
    neuralBadge.style.display = 'inline';
    neuralBadge.textContent = `Neural: ${ch.toFixed(3)}`;
}

// ============================================================================
// State updates from C++ (live dashboard protocol)
// ============================================================================

function onState(data) {
    // Handle live state updates (status, current params, etc.)
    if (data.status) {
        document.getElementById('audio-info').textContent = `Status: ${data.status}`;
    }
}

// ============================================================================
// Audio Playback (ByteBeat formula evaluation in browser)
// ============================================================================

function initAudio() {
    if (!audioCtx) {
        audioCtx = new (window.AudioContext || window.webkitAudioContext)({ sampleRate: 8000 });
    }
    return audioCtx;
}

function playFormula() {
    if (!results || selectedIdx < 0) return;
    const p = results.parameterizations[selectedIdx];
    const expr = p.expression;

    const ctx = initAudio();
    const duration = 4;
    const sampleRate = 8000;
    const numSamples = sampleRate * duration;

    const buffer = ctx.createBuffer(1, numSamples, sampleRate);
    const data = buffer.getChannelData(0);

    const a = parseInt(document.getElementById('slider-a').value);
    const b = parseInt(document.getElementById('slider-b').value);

    // Evaluate formula in JavaScript
    for (let t = 0; t < numSamples; t++) {
        try {
            const val = evalBytebeat(expr, t, a, b);
            data[t] = ((val & 0xFF) - 128) / 128;
        } catch (e) {
            data[t] = 0;
        }
    }

    const source = ctx.createBufferSource();
    source.buffer = buffer;
    source.connect(ctx.destination);

    if (isPlaying) {
        // Stop would need tracking the source
    }
    source.start();
    isPlaying = true;
    source.onended = () => { isPlaying = false; };
}

// Simple ByteBeat expression evaluator (JavaScript)
function evalBytebeat(expr, t, a, b) {
    // Replace parameter names and evaluate
    // This is a simplified eval — works for most ByteBeat formulas
    try {
        const fn = new Function('t', 'a', 'b',
            'return (' + expr.replace(/\bt\b/g, 't').replace(/\ba\b/g, 'a').replace(/\bb\b/g, 'b') + ') | 0');
        return fn(t, a, b);
    } catch (e) {
        return 0;
    }
}

// ============================================================================
// UI Event Handlers
// ============================================================================

document.getElementById('search-btn').addEventListener('click', () => {
    const formula = document.getElementById('formula-input').value.trim();
    if (!formula) return;

    fetch('/api/search', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ formula })
    });

    document.getElementById('results-list').innerHTML =
        '<div style="color:#8b949e; font-size:13px; padding:8px;">Searching...</div>';
    selectedIdx = -1;
});

document.getElementById('formula-input').addEventListener('keydown', (e) => {
    if (e.key === 'Enter') document.getElementById('search-btn').click();
});

document.getElementById('slider-a').addEventListener('input', (e) => {
    document.getElementById('val-a').textContent = e.target.value;
    if (results && selectedIdx >= 0) {
        renderSurface(results.parameterizations[selectedIdx]);
    }
});

document.getElementById('slider-b').addEventListener('input', (e) => {
    document.getElementById('val-b').textContent = e.target.value;
    if (results && selectedIdx >= 0) {
        renderSurface(results.parameterizations[selectedIdx]);
    }
});

document.getElementById('play-btn').addEventListener('click', playFormula);

// Canvas click to select point on surface
document.getElementById('surface-canvas').addEventListener('click', (e) => {
    // For now, just re-render — full click-to-param mapping would need inverse projection
});

// Handle window resize
window.addEventListener('resize', () => {
    if (results && selectedIdx >= 0) {
        renderSurface(results.parameterizations[selectedIdx]);
    }
});

// ============================================================================
// Utility
// ============================================================================

function escapeHtml(text) {
    const div = document.createElement('div');
    div.textContent = text;
    return div.innerHTML;
}

// ============================================================================
// Init
// ============================================================================

connect();

// Also fetch results via REST on load
fetch('/api/results')
    .then(r => r.json())
    .then(data => {
        if (data.parameterizations && data.parameterizations.length > 0) {
            onResults(data);
        }
    })
    .catch(() => {});
