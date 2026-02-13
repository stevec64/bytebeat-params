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
let scriptNode = null;      // ScriptProcessorNode for continuous playback
let playbackT = 0;          // Running t counter (never resets while playing)
let playbackExpr = '';      // Current expression being played
let searchPending = null;   // Formula we're currently searching for (null = idle)
let userEditedFormula = false;  // True once user has typed/pasted into formula input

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
            } else if (msg.type === 'batch-results') {
                onBatchResults(msg.data);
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

    // Hide progress, re-enable search button
    document.getElementById('search-progress').style.display = 'none';
    document.getElementById('search-btn').disabled = false;
    document.getElementById('search-btn').textContent = 'Search';

    // Only auto-fill formula on initial load (before user has interacted)
    if (data.formula && !userEditedFormula) {
        document.getElementById('formula-input').value = data.formula;
    }
    // Clear pending state when results arrive for our search
    if (searchPending && data.formula === searchPending) {
        searchPending = null;
        userEditedFormula = false;  // Reset: results now match what's displayed
    }

    // Update parameterizability badge
    updateParamBadge(data.parameterizability);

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

function updateParamBadge(p) {
    const badge = document.getElementById('param-badge');
    const tierEl = document.getElementById('param-tier');
    const scoreEl = document.getElementById('param-score');
    const detailEl = document.getElementById('param-detail');

    if (!p) {
        badge.style.display = 'none';
        return;
    }

    badge.style.display = 'block';
    badge.className = 'param-badge ' + p.tier;
    tierEl.textContent = p.tier;
    scoreEl.textContent = ` (${p.score.toFixed(3)})`;

    const tierMessages = {
        excellent: 'Rich parameter space — smooth control with varied, musical output across most of the grid.',
        good: 'Usable parameter space — moderate variation with decent musical quality.',
        fair: 'Limited parameterizability — some variation but many parameter values produce poor audio.',
        poor: 'Not a good candidate — most parameter values produce noise or silence. Try a different formula.'
    };
    const msg = tierMessages[p.tier] || '';
    const pass = (p.bestPassFraction * 100).toFixed(0);
    const neural = p.bestMeanNeural.toFixed(2);
    detailEl.textContent = `${msg} Pass: ${pass}%, Neural: ${neural}`;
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
        sliderB.parentElement.style.display = 'block';
    } else {
        sliderB.parentElement.style.display = 'none';
    }
    document.getElementById('val-b').textContent = sliderB.value;

    // Update scores
    const s = p.scores;
    document.getElementById('score-smooth').textContent = s.smoothness.toFixed(4);
    document.getElementById('score-var-a').textContent = (s.varianceA || 0).toFixed(2);
    document.getElementById('score-var-b').textContent = (s.varianceB || 0).toFixed(2);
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
// 3D Surface Visualization — Interactive with rotation, perspective, axes
// ============================================================================

// View state
let viewAz = -135;   // Azimuth (degrees, horizontal rotation)
let viewEl = 25;     // Elevation (degrees, vertical tilt)
let viewZoom = 1.0;  // Zoom factor (1.0 = default)
const ZOOM_MIN = 0.3, ZOOM_MAX = 5.0, ZOOM_DEFAULT = 1.0;
let isDragging = false;
let dragStartX = 0, dragStartY = 0;
let dragStartAz = 0, dragStartEl = 0;

// Projected grid points for click-to-select (populated during render)
let projectedGrid = [];  // [{sx, sy, i, j}]

// Mathematica-inspired color scheme (blue → cyan → green → yellow → orange)
function mathColor(v) {
    v = Math.max(0, Math.min(1, v));
    const stops = [
        [0.00, 59, 76, 192],   // deep blue
        [0.25, 98, 141, 208],  // steel blue
        [0.50, 140, 198, 168], // teal/sage
        [0.75, 220, 195, 105], // warm gold
        [1.00, 234, 137, 53],  // orange
    ];
    for (let k = 0; k < stops.length - 1; k++) {
        if (v <= stops[k + 1][0]) {
            const t = (v - stops[k][0]) / (stops[k + 1][0] - stops[k][0]);
            const r = Math.round(stops[k][1] + t * (stops[k + 1][1] - stops[k][1]));
            const g = Math.round(stops[k][2] + t * (stops[k + 1][2] - stops[k][2]));
            const b = Math.round(stops[k][3] + t * (stops[k + 1][3] - stops[k][3]));
            return `rgb(${r},${g},${b})`;
        }
    }
    return `rgb(234,137,53)`;
}

function setupCanvas(container) {
    const canvas = document.getElementById('surface-canvas');
    const rect = container.getBoundingClientRect();
    canvas.width = rect.width * devicePixelRatio;
    canvas.height = rect.height * devicePixelRatio;
    canvas.style.width = rect.width + 'px';
    canvas.style.height = rect.height + 'px';
    const ctx = canvas.getContext('2d');
    ctx.scale(devicePixelRatio, devicePixelRatio);
    ctx.clearRect(0, 0, rect.width, rect.height);
    return { ctx, w: rect.width, h: rect.height };
}

function renderSurface(p) {
    const container = document.getElementById('surface-container');
    const placeholder = document.getElementById('surface-placeholder');
    if (!p.qualityGrid || !p.qualityGrid.heights) {
        placeholder.style.display = 'flex';
        return;
    }
    placeholder.style.display = 'none';
    render3D(p);
}

function render3D(p) {
    const container = document.getElementById('surface-container');
    const { ctx, w, h } = setupCanvas(container);

    // White background (Mathematica-style)
    ctx.fillStyle = '#ffffff';
    ctx.fillRect(0, 0, w, h);

    const grid = p.qualityGrid;
    const rows = grid.heights.length;
    const cols = grid.heights[0].length;
    const rangeA = grid.rangeA;
    const rangeB = grid.rangeB;

    // Slider crosshair
    const curA = parseInt(document.getElementById('slider-a').value);
    const curB = parseInt(document.getElementById('slider-b').value);
    const crossI = rows > 1 ? Math.round((curA - rangeA[0]) / (rangeA[1] - rangeA[0]) * (rows - 1)) : 0;
    const crossJ = cols > 1 ? Math.round((curB - rangeB[0]) / (rangeB[1] - rangeB[0]) * (cols - 1)) : 0;

    // Height stats
    let minH = Infinity, maxH = -Infinity;
    for (let i = 0; i < rows; i++)
        for (let j = 0; j < cols; j++) {
            if (grid.heights[i][j] < minH) minH = grid.heights[i][j];
            if (grid.heights[i][j] > maxH) maxH = grid.heights[i][j];
        }
    const hRange = maxH - minH;

    // 3D projection: rotation + perspective
    const az = viewAz * Math.PI / 180;
    const el = viewEl * Math.PI / 180;
    const cosA = Math.cos(az), sinA = Math.sin(az);
    const cosE = Math.cos(el), sinE = Math.sin(el);
    const scale = Math.min(w, h) * 0.50 * viewZoom;
    const perspective = 4.0;  // distance factor (higher = less perspective)
    const cx = w / 2, cy = h * 0.55;

    // Transform a normalized 3D point [-0.5,0.5] to screen coords
    function project3D(nx, ny, nz) {
        // Rotate around Y (azimuth), then tilt by elevation around X
        const x1 = nx * cosA - ny * sinA;
        const y1 = nx * sinA + ny * cosA;
        const z1 = nz;
        const x2 = x1;
        const y2 = y1 * cosE - z1 * sinE;
        const z2 = y1 * sinE + z1 * cosE;
        // Perspective
        const pf = perspective / (perspective + y2);
        return [cx + x2 * scale * pf, cy - z2 * scale * pf, y2];
    }

    // Map grid (i,j,h) to normalized coords: x=[-0.5,0.5], y=[-0.5,0.5], z=[0,height]
    function gridToWorld(i, j, rawH) {
        const nx = (j / (cols - 1)) - 0.5;
        const ny = (i / (rows - 1)) - 0.5;
        const nz = rawH * 0.6;  // scale height to look proportional
        return project3D(nx, ny, nz);
    }

    // Axis corner: (0,0,0) in grid space
    function axisPoint(ai, aj, ah) {
        const nx = aj - 0.5;
        const ny = ai - 0.5;
        const nz = ah * 0.6;
        return project3D(nx, ny, nz);
    }

    // --- Build projected grid point map for click-to-select ---
    projectedGrid = [];
    for (let i = 0; i < rows; i++) {
        for (let j = 0; j < cols; j++) {
            const [sx, sy] = gridToWorld(i, j, grid.heights[i][j]);
            projectedGrid.push({ sx, sy, i, j });
        }
    }

    // --- Build unified drawable list for depth sorting ---
    const drawables = [];

    // Surface faces
    for (let i = 0; i < rows - 1; i++) {
        for (let j = 0; j < cols - 1; j++) {
            const h00 = grid.heights[i][j];
            const h10 = grid.heights[i + 1][j];
            const h01 = grid.heights[i][j + 1];
            const h11 = grid.heights[i + 1][j + 1];
            const avgH = (h00 + h10 + h01 + h11) / 4;

            const p0 = gridToWorld(i, j, h00);
            const p1 = gridToWorld(i + 1, j, h10);
            const p2 = gridToWorld(i + 1, j + 1, h11);
            const p3 = gridToWorld(i, j + 1, h01);

            const depth = (p0[2] + p1[2] + p2[2] + p3[2]) / 4;
            const isCross = (i === crossI || i === crossI - 1) && (j === crossJ || j === crossJ - 1);

            drawables.push({ depth, draw: () => {
                ctx.beginPath();
                ctx.moveTo(p0[0], p0[1]);
                ctx.lineTo(p1[0], p1[1]);
                ctx.lineTo(p2[0], p2[1]);
                ctx.lineTo(p3[0], p3[1]);
                ctx.closePath();
                ctx.fillStyle = isCross ? '#f0d020' : mathColor(avgH);
                ctx.fill();
                ctx.strokeStyle = 'rgba(0,0,0,0.25)';
                ctx.lineWidth = 1.0;
                ctx.stroke();
            }});
        }
    }

    // Axis line segments (broken into pieces for proper depth interleaving)
    const axisColor = '#333333';
    const tickColor = '#555555';
    const labelColor = '#444444';
    const axisSegs = 8;

    // Helper: add axis segment drawables
    function addAxisSegments(fromAi, fromAj, fromAh, toAi, toAj, toAh) {
        for (let s = 0; s < axisSegs; s++) {
            const t0 = s / axisSegs, t1 = (s + 1) / axisSegs;
            const ai0 = fromAi + t0 * (toAi - fromAi);
            const aj0 = fromAj + t0 * (toAj - fromAj);
            const ah0 = fromAh + t0 * (toAh - fromAh);
            const ai1 = fromAi + t1 * (toAi - fromAi);
            const aj1 = fromAj + t1 * (toAj - fromAj);
            const ah1 = fromAh + t1 * (toAh - fromAh);
            const sp0 = axisPoint(ai0, aj0, ah0);
            const sp1 = axisPoint(ai1, aj1, ah1);
            const depth = (sp0[2] + sp1[2]) / 2;
            drawables.push({ depth, draw: () => {
                ctx.strokeStyle = axisColor;
                ctx.lineWidth = 1.5;
                ctx.beginPath();
                ctx.moveTo(sp0[0], sp0[1]);
                ctx.lineTo(sp1[0], sp1[1]);
                ctx.stroke();
            }});
        }
    }

    // A axis: (0,0,0) → (1,0,0)
    addAxisSegments(0, 0, 0, 1, 0, 0);
    // B axis: (0,0,0) → (0,1,0)
    addAxisSegments(0, 0, 0, 0, 1, 0);
    // Z axis: (0,0,0) → (0,0,1)
    addAxisSegments(0, 0, 0, 0, 0, 1.0);

    // Tick marks + labels on A axis
    for (let t = 0; t <= 4; t++) {
        const frac = t / 4;
        const p = axisPoint(frac, 0, 0);
        const p2 = axisPoint(frac, -0.04, 0);
        const pLabel = axisPoint(frac, -0.07, 0);
        const val = rangeA[0] + frac * (rangeA[1] - rangeA[0]);
        const valStr = Math.round(val).toString();
        const depth = p[2];
        drawables.push({ depth, draw: () => {
            ctx.strokeStyle = tickColor; ctx.lineWidth = 1;
            ctx.beginPath(); ctx.moveTo(p[0], p[1]); ctx.lineTo(p2[0], p2[1]); ctx.stroke();
            ctx.fillStyle = labelColor;
            ctx.font = '12px Consolas, monospace';
            ctx.textAlign = 'center';
            ctx.fillText(valStr, pLabel[0], pLabel[1] + 5);
        }});
    }
    // A label
    {
        const aLabel = axisPoint(0.5, -0.12, 0);
        drawables.push({ depth: aLabel[2], draw: () => {
            ctx.font = 'bold 14px Segoe UI, sans-serif';
            ctx.fillStyle = '#222222'; ctx.textAlign = 'center';
            ctx.fillText('a', aLabel[0], aLabel[1] + 18);
        }});
    }

    // Tick marks + labels on B axis
    for (let t = 0; t <= 4; t++) {
        const frac = t / 4;
        const p = axisPoint(0, frac, 0);
        const p2 = axisPoint(-0.04, frac, 0);
        const pLabel = axisPoint(-0.07, frac, 0);
        const val = rangeB[0] + frac * (rangeB[1] - rangeB[0]);
        const valStr = Math.round(val).toString();
        const depth = p[2];
        drawables.push({ depth, draw: () => {
            ctx.strokeStyle = tickColor; ctx.lineWidth = 1;
            ctx.beginPath(); ctx.moveTo(p[0], p[1]); ctx.lineTo(p2[0], p2[1]); ctx.stroke();
            ctx.fillStyle = labelColor;
            ctx.font = '12px Consolas, monospace';
            ctx.textAlign = 'center';
            ctx.fillText(valStr, pLabel[0], pLabel[1] + 5);
        }});
    }
    // B label
    {
        const bLabel = axisPoint(-0.12, 0.5, 0);
        drawables.push({ depth: bLabel[2], draw: () => {
            ctx.font = 'bold 14px Segoe UI, sans-serif';
            ctx.fillStyle = '#222222'; ctx.textAlign = 'center';
            ctx.fillText('b', bLabel[0], bLabel[1] + 18);
        }});
    }

    // Tick marks + labels on Z axis (quality)
    for (let t = 0; t <= 4; t++) {
        const val = t / 4;
        const p = axisPoint(0, 0, val);
        const p2 = axisPoint(-0.04, -0.04, val);
        const pLabel = axisPoint(-0.07, -0.07, val);
        const valStr = val.toFixed(1);
        const depth = p[2];
        drawables.push({ depth, draw: () => {
            ctx.strokeStyle = tickColor; ctx.lineWidth = 1;
            ctx.beginPath(); ctx.moveTo(p[0], p[1]); ctx.lineTo(p2[0], p2[1]); ctx.stroke();
            ctx.fillStyle = labelColor;
            ctx.font = '12px Consolas, monospace';
            ctx.textAlign = 'right';
            ctx.fillText(valStr, pLabel[0] - 2, pLabel[1] + 4);
        }});
    }
    // Quality label
    {
        const zLabel = axisPoint(-0.12, -0.12, 0.55);
        drawables.push({ depth: zLabel[2], draw: () => {
            ctx.font = 'bold 13px Segoe UI, sans-serif';
            ctx.fillStyle = '#222222'; ctx.textAlign = 'center';
            ctx.fillText('quality', zLabel[0], zLabel[1]);
        }});
    }

    // Sort back-to-front (highest depth = furthest from camera = draw first)
    drawables.sort((a, b) => b.depth - a.depth);

    // --- Draw all elements in depth order ---
    for (const d of drawables) d.draw();

    // --- Crosshair marker ---
    const ci = Math.max(0, Math.min(rows - 1, crossI));
    const cj = Math.max(0, Math.min(cols - 1, crossJ));
    const ch = grid.heights[ci] ? grid.heights[ci][cj] || 0 : 0;
    const [mx, my] = gridToWorld(ci, cj, ch);

    ctx.beginPath();
    ctx.arc(mx, my, 6, 0, Math.PI * 2);
    ctx.fillStyle = '#ffffff';
    ctx.fill();
    ctx.strokeStyle = '#58a6ff';
    ctx.lineWidth = 2.5;
    ctx.stroke();

    // Value tooltip
    ctx.fillStyle = '#222222';
    ctx.font = '12px Consolas, monospace';
    ctx.textAlign = 'center';
    ctx.fillText(ch.toFixed(3), mx, my - 14);

    // --- Title ---
    ctx.fillStyle = '#222222';
    ctx.font = '14px Segoe UI, sans-serif';
    ctx.textAlign = 'center';
    ctx.fillText('Quality Surface', w / 2, 22);

    ctx.fillStyle = '#666666';
    ctx.font = '11px Segoe UI, sans-serif';
    if (hRange < 0.01) {
        ctx.fillText(`near-uniform: ${minH.toFixed(3)} \u2013 ${maxH.toFixed(3)}`, w / 2, 40);
    } else {
        ctx.fillText(`range: ${minH.toFixed(3)} \u2013 ${maxH.toFixed(3)}`, w / 2, 40);
    }

    // Neural badge
    const neuralBadge = document.getElementById('neural-badge');
    neuralBadge.style.display = 'inline';
    neuralBadge.textContent = `Neural: ${ch.toFixed(3)}`;
}

// --- Mouse drag rotation handlers ---
let wasDragged = false;  // Distinguish click from drag

(function initDragRotation() {
    const canvas = document.getElementById('surface-canvas');

    canvas.addEventListener('mousedown', (e) => {
        isDragging = true;
        wasDragged = false;
        dragStartX = e.clientX;
        dragStartY = e.clientY;
        dragStartAz = viewAz;
        dragStartEl = viewEl;
        canvas.style.cursor = 'grabbing';
    });

    window.addEventListener('mousemove', (e) => {
        if (!isDragging) return;
        const dx = e.clientX - dragStartX;
        const dy = e.clientY - dragStartY;
        if (Math.abs(dx) > 3 || Math.abs(dy) > 3) wasDragged = true;
        viewAz = dragStartAz + dx * 0.5;
        viewEl = Math.max(-89, Math.min(89, dragStartEl + dy * 0.5));
        if (results && selectedIdx >= 0) {
            renderSurface(results.parameterizations[selectedIdx]);
        }
    });

    window.addEventListener('mouseup', () => {
        if (isDragging) {
            isDragging = false;
            canvas.style.cursor = 'grab';
        }
    });

    canvas.style.cursor = 'grab';
})();

// ============================================================================
// State updates from C++ (live dashboard protocol)
// ============================================================================

function onState(data) {
    const progressEl = document.getElementById('search-progress');

    if (data.status === 'batch') {
        progressEl.style.display = 'block';
        const pct = data.progressPct || 0;
        document.getElementById('progress-bar').style.width = pct + '%';
        document.getElementById('progress-pct').textContent = Math.round(pct) + '%';
        document.getElementById('progress-label').textContent =
            `Batch ${data.batchProgress}/${data.batchTotal}`;
        document.getElementById('progress-expr').textContent = data.batchFormula || '';
        document.getElementById('search-btn').disabled = true;
        document.getElementById('batch-btn').disabled = true;
        document.getElementById('batch-btn').textContent = 'Batch searching...';
    } else if (data.status === 'searching' && data.progressTotal > 0) {
        progressEl.style.display = 'block';
        const pct = data.progressPct || 0;
        document.getElementById('progress-bar').style.width = pct + '%';
        document.getElementById('progress-pct').textContent = Math.round(pct) + '%';
        document.getElementById('progress-label').textContent =
            `Evaluating ${data.progress}/${data.progressTotal}`;
        document.getElementById('progress-expr').textContent = data.currentExpr || '';
        document.getElementById('search-btn').disabled = true;
        document.getElementById('search-btn').textContent = 'Searching...';
    } else if (data.status === 'error') {
        progressEl.style.display = 'none';
        document.getElementById('search-btn').disabled = false;
        document.getElementById('search-btn').textContent = 'Search';
        document.getElementById('batch-btn').disabled = false;
        document.getElementById('batch-btn').textContent = 'Batch Search (All Classics)';
        searchPending = null;
        document.getElementById('results-list').innerHTML =
            `<div style="color:#f85149; font-size:13px; padding:8px;">Search failed: ${data.error || 'unknown error'}</div>`;
    } else {
        progressEl.style.display = 'none';
        document.getElementById('search-btn').disabled = false;
        document.getElementById('search-btn').textContent = 'Search';
        document.getElementById('batch-btn').disabled = false;
        document.getElementById('batch-btn').textContent = 'Batch Search (All Classics)';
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

function setPlayingState(playing) {
    isPlaying = playing;
    const playBtn = document.getElementById('play-btn');
    const stopBtn = document.getElementById('stop-btn');
    if (playing) {
        playBtn.style.display = 'none';
        stopBtn.style.display = '';
        stopBtn.disabled = false;
    } else {
        playBtn.style.display = '';
        stopBtn.style.display = 'none';
        stopBtn.disabled = true;
    }
}

function stopPlayback() {
    if (scriptNode) {
        scriptNode.disconnect();
        scriptNode = null;
    }
    setPlayingState(false);
}

// Compile expression to a reusable function (avoids new Function() per sample)
let compiledFn = null;
let compiledExpr = '';

function compileExpr(expr) {
    if (expr !== compiledExpr) {
        try {
            compiledFn = new Function('t', 'a', 'b',
                'return (' + expr + ') | 0');
            compiledExpr = expr;
        } catch (e) {
            compiledFn = () => 0;
            compiledExpr = expr;
        }
    }
    return compiledFn;
}

function playFormula() {
    if (!results || selectedIdx < 0) return;

    // Stop any current playback first
    stopPlayback();

    const p = results.parameterizations[selectedIdx];
    playbackExpr = p.expression;
    const fn = compileExpr(playbackExpr);

    const ctx = initAudio();

    // ScriptProcessor generates audio continuously, reading slider values in real-time
    scriptNode = ctx.createScriptProcessor(2048, 0, 1);
    scriptNode.onaudioprocess = (e) => {
        const output = e.outputBuffer.getChannelData(0);
        const a = parseInt(document.getElementById('slider-a').value);
        const b = parseInt(document.getElementById('slider-b').value);
        const evalFn = compiledFn;
        for (let i = 0; i < output.length; i++) {
            try {
                const val = evalFn(playbackT, a, b);
                output[i] = ((val & 0xFF) - 128) / 128;
            } catch (e) {
                output[i] = 0;
            }
            playbackT++;
        }
    };
    scriptNode.connect(ctx.destination);
    setPlayingState(true);
}

// ============================================================================
// UI Event Handlers
// ============================================================================

document.getElementById('search-btn').addEventListener('click', () => {
    const formula = document.getElementById('formula-input').value.trim();
    if (!formula) return;

    const gridSize = parseInt(document.getElementById('grid-size').value) || 64;

    fetch('/api/search', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ formula, gridSize })
    });

    searchPending = formula;
    document.getElementById('results-list').innerHTML =
        '<div style="color:#8b949e; font-size:13px; padding:8px;">Searching...</div>';
    document.getElementById('param-badge').style.display = 'none';
    document.getElementById('search-progress').style.display = 'block';
    document.getElementById('progress-bar').style.width = '0%';
    document.getElementById('progress-pct').textContent = '0%';
    document.getElementById('progress-label').textContent = 'Starting search...';
    document.getElementById('progress-expr').textContent = '';
    document.getElementById('search-btn').disabled = true;
    document.getElementById('search-btn').textContent = 'Searching...';
    selectedIdx = -1;
});

document.getElementById('formula-input').addEventListener('input', () => {
    userEditedFormula = true;
});

document.getElementById('formula-input').addEventListener('keydown', (e) => {
    if (e.key === 'Enter' && (e.ctrlKey || e.shiftKey)) {
        e.preventDefault();
        document.getElementById('search-btn').click();
    }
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
document.getElementById('stop-btn').addEventListener('click', stopPlayback);

// Canvas click to select point on surface via nearest projected grid point
document.getElementById('surface-canvas').addEventListener('click', (e) => {
    if (wasDragged) return;  // Ignore click after drag rotation
    if (!results || selectedIdx < 0 || projectedGrid.length === 0) return;
    const p = results.parameterizations[selectedIdx];
    if (!p || !p.qualityGrid) return;

    const canvas = document.getElementById('surface-canvas');
    const rect = canvas.getBoundingClientRect();
    const mx = e.clientX - rect.left;
    const my = e.clientY - rect.top;

    // Find nearest projected grid point
    let bestDist = Infinity, bestPt = null;
    for (const pt of projectedGrid) {
        const dx = pt.sx - mx, dy = pt.sy - my;
        const d = dx * dx + dy * dy;
        if (d < bestDist) { bestDist = d; bestPt = pt; }
    }

    if (!bestPt || bestDist > 2500) return;  // ignore clicks far from surface (>50px)

    const grid = p.qualityGrid;
    const rows = grid.heights.length;
    const cols = grid.heights[0].length;
    const valA = Math.round(grid.rangeA[0] + (bestPt.i / (rows - 1)) * (grid.rangeA[1] - grid.rangeA[0]));
    const valB = Math.round(grid.rangeB[0] + (bestPt.j / (cols - 1)) * (grid.rangeB[1] - grid.rangeB[0]));

    const sliderA = document.getElementById('slider-a');
    const sliderB = document.getElementById('slider-b');
    sliderA.value = Math.max(sliderA.min, Math.min(sliderA.max, valA));
    sliderB.value = Math.max(sliderB.min, Math.min(sliderB.max, valB));
    document.getElementById('val-a').textContent = sliderA.value;
    document.getElementById('val-b').textContent = sliderB.value;

    renderSurface(p);
});

// Handle window resize
window.addEventListener('resize', () => {
    if (results && selectedIdx >= 0) {
        renderSurface(results.parameterizations[selectedIdx]);
    }
});

// Scroll wheel zoom on canvas
document.getElementById('surface-canvas').addEventListener('wheel', (e) => {
    e.preventDefault();
    const zoomSpeed = 0.001;
    viewZoom *= 1 - e.deltaY * zoomSpeed;
    viewZoom = Math.max(ZOOM_MIN, Math.min(ZOOM_MAX, viewZoom));
    if (results && selectedIdx >= 0) {
        renderSurface(results.parameterizations[selectedIdx]);
    }
}, { passive: false });

// Zoom buttons
document.getElementById('zoom-in-btn').addEventListener('click', () => {
    viewZoom = Math.min(ZOOM_MAX, viewZoom * 1.3);
    if (results && selectedIdx >= 0) renderSurface(results.parameterizations[selectedIdx]);
});
document.getElementById('zoom-out-btn').addEventListener('click', () => {
    viewZoom = Math.max(ZOOM_MIN, viewZoom / 1.3);
    if (results && selectedIdx >= 0) renderSurface(results.parameterizations[selectedIdx]);
});
document.getElementById('zoom-reset-btn').addEventListener('click', () => {
    viewZoom = ZOOM_DEFAULT;
    if (results && selectedIdx >= 0) renderSurface(results.parameterizations[selectedIdx]);
});

// ============================================================================
// Batch Search
// ============================================================================

function onBatchResults(data) {
    if (!data || !data.formulas || data.formulas.length === 0) return;

    const section = document.getElementById('batch-section');
    section.style.display = 'block';
    document.getElementById('batch-count').textContent = `(${data.formulas.length} formulas)`;

    const list = document.getElementById('batch-list');
    list.innerHTML = data.formulas.map((f, i) => `
        <div class="result-item" onclick="batchSelect(${i})" data-batch-idx="${i}">
            <span class="rank">#${f.rank}</span>
            <span class="score">${f.paramScore.toFixed(3)}</span>
            <span class="tier-badge ${f.tier}">${f.tier}</span>
            <div class="expr">${escapeHtml(f.formula)}</div>
            <div style="font-size:11px; color:#8b949e; margin-top:2px;">
                Best: ${escapeHtml(f.bestExpression)}
            </div>
        </div>
    `).join('');

    // Store batch data for selection
    window._batchData = data.formulas;
}

function batchSelect(idx) {
    if (!window._batchData || !window._batchData[idx]) return;
    const f = window._batchData[idx];

    // Set the formula input and trigger a search on this formula
    document.getElementById('formula-input').value = f.formula;
    userEditedFormula = false;
    document.getElementById('search-btn').click();
}

document.getElementById('batch-btn').addEventListener('click', () => {
    const gridSize = parseInt(document.getElementById('grid-size').value) || 32;

    fetch('/api/batch-search', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ gridSize })
    });

    document.getElementById('batch-btn').disabled = true;
    document.getElementById('batch-btn').textContent = 'Batch searching...';
    document.getElementById('search-btn').disabled = true;
    document.getElementById('search-progress').style.display = 'block';
    document.getElementById('progress-bar').style.width = '0%';
    document.getElementById('progress-pct').textContent = '0%';
    document.getElementById('progress-label').textContent = 'Starting batch search...';
    document.getElementById('progress-expr').textContent = '';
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
