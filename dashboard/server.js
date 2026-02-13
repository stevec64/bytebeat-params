/**
 * ByteBeat Parameter Search Dashboard Server
 *
 * Watches live_state.json for search results and broadcasts via WebSocket.
 * Handles formula input and parameter control commands.
 * Serves frontend on port 3002.
 */

const express = require('express');
const http = require('http');
const WebSocket = require('ws');
const chokidar = require('chokidar');
const fs = require('fs');
const path = require('path');
const { spawn } = require('child_process');

const PORT = process.env.PORT || 3002;
const WATCH_DIR = process.env.WATCH_DIR || '../live_dashboard';
const RESULTS_DIR = process.env.RESULTS_DIR || '../output';

const watchDir = path.resolve(__dirname, WATCH_DIR);
const stateFilePath = path.join(watchDir, 'live_state.json');
const controlFilePath = path.join(watchDir, 'control.json');
const resultsPath = path.resolve(__dirname, RESULTS_DIR, 'results.json');

// Ensure directories exist
if (!fs.existsSync(watchDir)) fs.mkdirSync(watchDir, { recursive: true });

const app = express();
app.use(express.json());
app.use(express.static(path.join(__dirname, 'public'), {
    etag: false,
    setHeaders: (res, filePath) => {
        if (filePath.endsWith('.js') || filePath.endsWith('.css') || filePath.endsWith('.html')) {
            res.setHeader('Cache-Control', 'no-cache, no-store, must-revalidate');
        }
    }
}));

const server = http.createServer(app);
const wss = new WebSocket.Server({ server });

let clientCount = 0;

wss.on('connection', (ws) => {
    clientCount++;
    console.log(`Client connected (${clientCount} total)`);

    // Send current results
    sendCurrentResults(ws);

    ws.on('message', (message) => {
        try {
            const cmd = JSON.parse(message);
            handleCommand(cmd);
        } catch (err) {
            console.error('Invalid message:', err.message);
        }
    });

    ws.on('close', () => {
        clientCount--;
        console.log(`Client disconnected (${clientCount} remaining)`);
    });
});

function sendCurrentResults(ws) {
    if (fs.existsSync(resultsPath)) {
        try {
            const data = fs.readFileSync(resultsPath, 'utf8');
            ws.send(JSON.stringify({ type: 'results', data: JSON.parse(data) }));
        } catch (err) {
            console.log('Could not send results:', err.message);
        }
    }

    if (fs.existsSync(stateFilePath)) {
        try {
            const data = fs.readFileSync(stateFilePath, 'utf8');
            ws.send(JSON.stringify({ type: 'state', data: JSON.parse(data) }));
        } catch (err) {}
    }
}

function broadcastResults() {
    if (!fs.existsSync(resultsPath)) return;
    try {
        const data = fs.readFileSync(resultsPath, 'utf8');
        const msg = JSON.stringify({ type: 'results', data: JSON.parse(data) });
        wss.clients.forEach(ws => {
            if (ws.readyState === WebSocket.OPEN) ws.send(msg);
        });
    } catch (err) {}
}

function broadcastState() {
    if (!fs.existsSync(stateFilePath)) return;
    try {
        const data = fs.readFileSync(stateFilePath, 'utf8');
        const msg = JSON.stringify({ type: 'state', data: JSON.parse(data) });
        wss.clients.forEach(ws => {
            if (ws.readyState === WebSocket.OPEN) ws.send(msg);
        });
    } catch (err) {}
}

function handleCommand(cmd) {
    console.log('Command:', cmd.command, cmd);

    // Write control file for C++ to read
    try {
        fs.writeFileSync(controlFilePath, JSON.stringify(cmd));
    } catch (err) {
        console.error('Error writing control:', err.message);
    }
}

// API endpoints
app.get('/api/results', (req, res) => {
    if (fs.existsSync(resultsPath)) {
        res.sendFile(resultsPath);
    } else {
        res.json({ formula: null, parameterizations: [] });
    }
});

app.post('/api/search', (req, res) => {
    const { formula, gridSize, maxParams } = req.body;
    console.log('Search request:', formula);

    handleCommand({
        command: 'search',
        formula: formula,
        gridSize: gridSize || 64,
        maxParams: maxParams || 2
    });

    res.json({ status: 'started' });
});

app.post('/api/set-params', (req, res) => {
    const { paramA, paramB, selectedIndex } = req.body;
    handleCommand({
        command: 'set-params',
        paramA, paramB, selectedIndex
    });
    res.json({ status: 'ok' });
});

// Watch for file changes
const watcher = chokidar.watch([watchDir, path.dirname(resultsPath)], {
    persistent: true,
    ignoreInitial: true,
    awaitWriteFinish: { stabilityThreshold: 100, pollInterval: 50 }
});

watcher.on('change', (filePath) => {
    const basename = path.basename(filePath);
    if (basename === 'live_state.json') {
        broadcastState();
    } else if (basename === 'results.json') {
        broadcastResults();
    }
});

server.listen(PORT, () => {
    console.log(`ByteBeat Params Dashboard: http://localhost:${PORT}`);
    console.log(`Watching: ${watchDir}`);
    console.log(`Results: ${resultsPath}`);
});
