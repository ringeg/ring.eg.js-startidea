#!/usr/bin/env bash
# ============================================================
# funcEngin v2.1 — Universal Function Engine
# create.sh — Professional single-shot generator
# ============================================================
set -euo pipefail

ROOT="funcEngin"
echo "🚀 Creating funcEngin v2.1 in ./${ROOT} ..."

# ------------------------------------------------------------
# 1. هيكل المجلدات
# ------------------------------------------------------------
mkdir -p "${ROOT}"/{core,runtime,js,css,modules/{pdf,csv,ring},vendor}

# ------------------------------------------------------------
# 2. core/moduleContract.js
# ------------------------------------------------------------
cat > "${ROOT}/core/moduleContract.js" << 'EOF'
// core/moduleContract.js
(function () {
    'use strict';
    window.funcEngin = window.funcEngin || {};
    funcEngin.ModuleContract = {
        validate(moduleDef) {
            const errors = [];
            if (!moduleDef || typeof moduleDef !== 'object')
                return ['Module definition must be an object'];
            if (!moduleDef.name || typeof moduleDef.name !== 'string')
                errors.push('Module requires a string "name"');
            if (!moduleDef.version) errors.push('Module requires a "version"');
            if (!Array.isArray(moduleDef.mimeTypes) || moduleDef.mimeTypes.length === 0)
                errors.push('Module requires a non-empty "mimeTypes" array');

            const caps = moduleDef.capabilities || {};
            const handlers = {
                create: 'create', open: 'open',
                extract: 'extract', convert: 'convert', preview: 'preview'
            };
            for (const [cap, handler] of Object.entries(handlers)) {
                if (caps[cap] === true && typeof moduleDef[handler] !== 'function')
                    errors.push(`Capability "${cap}" declared but "${handler}()" missing`);
            }
            if (caps.convert === true &&
                (!moduleDef.conversions || typeof moduleDef.conversions !== 'object'))
                errors.push('Capability "convert" requires a "conversions" map');
            return errors;
        }
    };
})();
EOF

# ------------------------------------------------------------
# 3. core/conversionGraph.js
# ------------------------------------------------------------
cat > "${ROOT}/core/conversionGraph.js" << 'EOF'
// core/conversionGraph.js
(function () {
    'use strict';
    class ConversionGraph {
        constructor() { this.edges = new Map(); }

        registerEdge(fromType, toType, moduleName, converter) {
            if (!this.edges.has(fromType)) this.edges.set(fromType, new Map());
            this.edges.get(fromType).set(toType, { moduleName, converter });
        }

        unregisterModule(moduleName) {
            for (const [, targets] of this.edges) {
                for (const [to, info] of [...targets]) {
                    if (info.moduleName === moduleName) targets.delete(to);
                }
            }
        }

        findPath(fromType, toType) {
            if (fromType === toType) return [];
            const visited = new Set([fromType]);
            const queue = [[fromType, []]];
            while (queue.length) {
                const [cur, path] = queue.shift();
                const neighbors = this.edges.get(cur);
                if (!neighbors) continue;
                for (const [next, edge] of neighbors) {
                    const newPath = [...path, { from: cur, to: next, ...edge }];
                    if (next === toType) return newPath;
                    if (!visited.has(next)) {
                        visited.add(next);
                        queue.push([next, newPath]);
                    }
                }
            }
            return null;
        }

        async convert(fileRecord, toType) {
            const fromType = fileRecord.type || fileRecord.mimeType;
            const path = this.findPath(fromType, toType);
            if (!path) throw new Error(`No conversion path: "${fromType}" → "${toType}"`);
            let current = fileRecord;
            for (const step of path) {
                funcEngin.emit('convert:step', {
                    from: step.from, to: step.to, module: step.moduleName
                });
                current = await step.converter(current);
            }
            funcEngin.emit('convert:completed', {
                originalId: fileRecord.id,
                resultId: current.id || '(new)',
                fromType, toType,
                path: path.map(s => `${s.from}→${s.to}`)
            });
            return current;
        }

        availableFrom(fromType) {
            const n = this.edges.get(fromType);
            return n ? Array.from(n.keys()) : [];
        }
    }
    window.funcEngin = window.funcEngin || {};
    funcEngin.ConversionGraph = ConversionGraph;
    funcEngin.conversionGraph = new ConversionGraph();
})();
EOF

# ------------------------------------------------------------
# 4. core/funcEngin.js — النواة الرئيسية (مع إصلاح النسخ)
# ------------------------------------------------------------
cat > "${ROOT}/core/funcEngin.js" << 'EOF'
// core/funcEngin.js — v2.1
(function () {
    'use strict';
    class FuncEngin {
        constructor() {
            this.modules = new Map();
            this._files = new Map();       // 🔧 احتياط من التعارض مع funcEngin.files العام
            this.events = new Map();
            this.viewers = new Map();
            this.ranges = new Map();
            this._fileIdCounter = 0;
            this._rangeIdCounter = 0;
        }

        /* ============ Modules ============ */
        registerModule(name, moduleDef) {
            if (funcEngin.ModuleContract) {
                const errors = funcEngin.ModuleContract.validate(moduleDef);
                if (errors.length) {
                    throw new Error(`Invalid module "${name}":\n- ${errors.join('\n- ')}`);
                }
            }
            moduleDef.name = name;
            if (moduleDef.capabilities?.convert && moduleDef.conversions) {
                for (const [toType, converter] of Object.entries(moduleDef.conversions)) {
                    funcEngin.conversionGraph.registerEdge(
                        moduleDef.mimeTypes[0], toType, name,
                        converter.bind(moduleDef)
                    );
                }
            }
            this.modules.set(name, moduleDef);
            this.emit('module:registered', { name, module: moduleDef });
            return this;
        }

        module(name) {
            const mod = this.modules.get(name);
            if (!mod) throw new Error(`Module "${name}" not found`);
            return mod;
        }

        /* ============ Files ============ */
        createFileRecord({ name, type, mimeType, blob, url, range }) {
            const id = `file_${++this._fileIdCounter}`;
            const record = {
                id, name, type,
                mimeType: mimeType || this._typeToMime(type),
                blob: blob || null,
                url: url || (blob ? URL.createObjectURL(blob) : null),
                range: range || null,
                status: 'ready',
                createdAt: new Date().toISOString()
            };
            this._files.set(id, record);
            this.emit('file:created', record);
            return record;
        }

        getFile(id) { return this._files.get(id); }

        deleteFile(id) {
            const f = this._files.get(id);
            if (!f) return;
            if (f.url && f.url.startsWith('blob:')) URL.revokeObjectURL(f.url);
            this._files.delete(id);
            this.emit('file:deleted', { id });
        }

        /* ============ Range ============ */
        createRange({ start, end, type = 'rows' }) {
            const id = `range_${++this._rangeIdCounter}`;
            const range = { id, start, end, type };
            this.ranges.set(id, range);
            return range;
        }

        /* ============ Viewer ============ */
        registerViewer(mimeType, viewFn) {
            this.viewers.set(mimeType, viewFn);
            return this;
        }

        async preview(fileRecord, container) {
            const viewer = this.viewers.get(fileRecord.mimeType);
            if (!viewer) {
                this.emit('file:error', { file: fileRecord, error: 'No viewer' });
                throw new Error(`No viewer for mimeType: ${fileRecord.mimeType}`);
            }
            return await viewer(fileRecord, container);
        }

        /* ============ Events ============ */
        on(event, cb) {
            if (!this.events.has(event)) this.events.set(event, []);
            this.events.get(event).push(cb);
            return () => this.off(event, cb);
        }

        off(event, cb) {
            const list = this.events.get(event);
            if (!list) return;
            this.events.set(event, list.filter(f => f !== cb));
        }

        emit(event, payload) {
            const list = this.events.get(event) || [];
            list.forEach(cb => { try { cb(payload); } catch (e) { console.error(e); } });
            (this.events.get('*') || []).forEach(cb => cb({ event, payload }));
        }

        /* ============ Unified API ============ */
        async create({ type, name, data, download = false, preview = false,
                        previewContainer = null, range = null }) {
            const mod = this.module(type);
            if (typeof mod.create !== 'function')
                throw new Error(`Module "${type}" has no create()`);
            const result = await mod.create({ data, name, range });
            const fileRecord = this.createFileRecord({
                name: result.name || name,
                type,
                mimeType: result.mimeType,
                blob: result.blob,
                url: result.url,
                range
            });
            if (result.warnings) fileRecord.warnings = result.warnings;
            if (download) this.download(fileRecord);
            if (preview && previewContainer) {
                await this.preview(fileRecord, previewContainer);
            }
            return fileRecord;
        }

        async open({ type, url, container, range = null }) {
            const mod = this.module(type);
            if (typeof mod.open !== 'function')
                throw new Error(`Module "${type}" has no open()`);
            const result = await mod.open({ url, container, range });
            this.emit('file:loaded', result);
            return result;
        }

        async convert(fileRecord, toType) {
            const result = await funcEngin.conversionGraph.convert(fileRecord, toType);
            if (result.blob && !result.id) {
                return this.createFileRecord({
                    name: result.name || `${fileRecord.name}.${toType}`,
                    type: result.type || toType,
                    mimeType: result.mimeType,
                    blob: result.blob,
                    url: result.url
                });
            }
            return result;
        }

        download(fileRecord) {
            if (!fileRecord.url) {
                this.emit('file:error', { file: fileRecord, error: 'No URL' });
                return;
            }
            const a = document.createElement('a');
            a.href = fileRecord.url;
            a.download = fileRecord.name;
            document.body.appendChild(a);
            a.click();
            document.body.removeChild(a);
            this.emit('file:downloaded', fileRecord);
        }

        _typeToMime(type) {
            return ({
                pdf: 'application/pdf', txt: 'text/plain', html: 'text/html',
                csv: 'text/csv', json: 'application/json',
                js: 'application/javascript', ring: 'text/x-ring'
            })[type] || 'application/octet-stream';
        }
    }

    // --- Singleton ---
    window.funcEngin = window.funcEngin || {};
    const instance = new FuncEngin();
    if (window.funcEngin.conversionGraph) {
        instance.conversionGraph = window.funcEngin.conversionGraph;
    }
    Object.assign(window.funcEngin, instance);

    // 🔧 الإصلاح الحاسم: نسخ دوال الـ prototype (registerModule/create/convert...)
    //    Object.assign لا ينسخ دوال الـ prototype! كان كل شيء يعمل في الفراغ.
    Object.getOwnPropertyNames(FuncEngin.prototype).forEach(name => {
        if (name !== 'constructor' && typeof instance[name] === 'function') {
            window.funcEngin[name] = instance[name].bind(instance);
        }
    });

    window.funcEngin.FuncEngin = FuncEngin;
})();
EOF

# ------------------------------------------------------------
# 5. core/moduleManager.js
# ------------------------------------------------------------
cat > "${ROOT}/core/moduleManager.js" << 'EOF'
// core/moduleManager.js
(function () {
    'use strict';
    const orig = funcEngin.registerModule;
    funcEngin.registerModule = function (name, moduleDef) {
        if (!moduleDef || typeof moduleDef !== 'object')
            throw new Error(`Module "${name}" must be an object`);
        if (typeof moduleDef.create !== 'function' &&
            typeof moduleDef.open !== 'function' &&
            typeof moduleDef.extract !== 'function')
            throw new Error(`Module "${name}" must implement create/open/extract`);
        return orig(name, moduleDef);
    };
    funcEngin.listModules = () => Array.from(funcEngin.modules.keys());
    funcEngin.moduleInfo = (name) => {
        const m = funcEngin.module(name);
        return {
            name: m.name, version: m.version,
            mimeTypes: m.mimeTypes,
            capabilities: m.capabilities || {},
            conversions: m.conversions ? Object.keys(m.conversions) : []
        };
    };
})();
EOF

# ------------------------------------------------------------
# 6. core/fileManager.js — إصلاح كامل
# ------------------------------------------------------------
cat > "${ROOT}/core/fileManager.js" << 'EOF'
// core/fileManager.js — v2.1 (reads from _files Map directly)
(function () {
    'use strict';
    const F = funcEngin;
    F.files = {
        get: (id) => F.getFile(id),
        delete: (id) => F.deleteFile(id),
        list: () => Array.from(F._files.values()),
        create: (data) => F.createFileRecord(data),
        find: (predicate) => Array.from(F._files.values()).find(predicate),
        byName: (name) => Array.from(F._files.values()).find(f => f.name === name),
        count: () => F._files.size
    };
})();
EOF

# ------------------------------------------------------------
# 7. core/rangeManager.js
# ------------------------------------------------------------
cat > "${ROOT}/core/rangeManager.js" << 'EOF'
// core/rangeManager.js
(function () {
    'use strict';
    funcEngin.range = {
        create: (r) => funcEngin.createRange(r),
        get: (id) => funcEngin.ranges.get(id),
        list: () => Array.from(funcEngin.ranges.values()),
        validate: (range, total) => {
            if (!range) return true;
            if (range.start < 1 || range.end < range.start) return false;
            if (total !== undefined && range.end > total) return false;
            return true;
        }
    };
})();
EOF

# ------------------------------------------------------------
# 8. core/viewerManager.js
# ------------------------------------------------------------
cat > "${ROOT}/core/viewerManager.js" << 'EOF'
// core/viewerManager.js
(function () {
    'use strict';
    funcEngin.viewer = {
        register: (mimeType, viewFn) => funcEngin.registerViewer(mimeType, viewFn),
        render: (fileRecord, container) => funcEngin.preview(fileRecord, container),
        registered: () => Array.from(funcEngin.viewers.keys())
    };
})();
EOF

# ------------------------------------------------------------
# 9. core/eventManager.js
# ------------------------------------------------------------
cat > "${ROOT}/core/eventManager.js" << 'EOF'
// core/eventManager.js
(function () {
    'use strict';
    funcEngin.events = {
        on: (event, cb) => funcEngin.on(event, cb),
        off: (event, cb) => funcEngin.off(event, cb),
        emit: (event, payload) => funcEngin.emit(event, payload),
        list: () => Array.from(funcEngin.events.keys())
    };
})();
EOF

# ------------------------------------------------------------
# 10. runtime/ring-bridge.js — إصلاح recursion
# ------------------------------------------------------------
cat > "${ROOT}/runtime/ring-bridge.js" << 'EOF'
// runtime/ring-bridge.js — v2.1 (no more infinite recursion)
(function () {
    'use strict';
    const CDN = 'https://mayouni.github.io/ringscript/ringscript.js';
    const bridge = {
        _loaded: false,
        _promise: null,
        _lib: null,

        async boot() {
            if (this._lib) return;
            if (this._promise) return this._promise;
            if (window.RingScript && typeof window.RingScript.run === 'function') {
                this._lib = window.RingScript;
                this._loaded = true;
                return;
            }
            this._promise = new Promise((resolve, reject) => {
                const s = document.createElement('script');
                s.src = CDN;
                s.onload = async () => {
                    try {
                        const lib = window.RingScript;
                        if (lib && typeof lib.boot === 'function') await lib.boot();
                        this._lib = lib;
                        this._loaded = true;
                        resolve();
                    } catch (e) { reject(e); }
                };
                s.onerror = () => reject(new Error('Failed to load RingScript from CDN'));
                document.head.appendChild(s);
            });
            return this._promise;
        },

        async run(code, vars = {}) {
            await this.boot();
            if (!this._lib || typeof this._lib.run !== 'function')
                throw new Error('RingScript.run() not available');
            return (await this._lib.run(code, vars)) || {};
        }
    };
    window.funcEngin = window.funcEngin || {};
    funcEngin.ringBridge = bridge;
})();
EOF

# ------------------------------------------------------------
# 11. modules/pdf/pdf.config.js
# ------------------------------------------------------------
cat > "${ROOT}/modules/pdf/pdf.config.js" << 'EOF'
// modules/pdf/pdf.config.js
(function () {
    'use strict';
    funcEngin.pdfConfig = {
        pdfjsWorker: 'https://cdnjs.cloudflare.com/ajax/libs/pdf.js/3.11.174/pdf.worker.min.js',
        pdfjsViewer: 'https://mozilla.github.io/pdf.js/web/viewer.html',
        defaultFont: 'Times-Roman',
        defaultPageSize: 'A4',
        useRingPDFGen: true,
        fallbackToJsPDF: true
    };
})();
EOF

# ------------------------------------------------------------
# 12. modules/pdf/pdf.module.js
# ------------------------------------------------------------
cat > "${ROOT}/modules/pdf/pdf.module.js" << 'EOF'
// modules/pdf/pdf.module.js
(function () {
    'use strict';
    const cfg = funcEngin.pdfConfig || {};

    const PDFModule = {
        name: 'pdf',
        version: '2.1.0',
        mimeTypes: ['application/pdf'],
        capabilities: {
            create: true, open: true,
            extract: true, convert: true, preview: true
        },
        conversions: {
            'text/plain': async function (rec) {
                const { text } = await this.extract(rec, 'text');
                const blob = new Blob([text], { type: 'text/plain' });
                return {
                    blob, name: rec.name.replace(/\.pdf$/i, '.txt'),
                    mimeType: 'text/plain', url: URL.createObjectURL(blob),
                    type: 'txt'
                };
            },
            'text/html': async function (rec) {
                const { html } = await this.extract(rec, 'html');
                const blob = new Blob([html], { type: 'text/html' });
                return {
                    blob, name: rec.name.replace(/\.pdf$/i, '.html'),
                    mimeType: 'text/html', url: URL.createObjectURL(blob),
                    type: 'html'
                };
            }
        },

        async create({ data, name = 'document.pdf', range = null }) {
            let content = data;
            if (data instanceof HTMLElement) content = data.innerHTML;
            let blob;
            try {
                if (cfg.useRingPDFGen !== false) {
                    blob = await this._generateWithRing(content, range);
                } else {
                    throw new Error('RingPDFGen disabled');
                }
            } catch (e) {
                console.warn('[pdf] RingPDFGen failed:', e.message);
                if (cfg.fallbackToJsPDF !== false) {
                    blob = await this._generateWithJsPDF(content, range);
                } else {
                    throw e;
                }
            }
            return {
                blob, name, mimeType: 'application/pdf',
                url: URL.createObjectURL(blob)
            };
        },

        async _generateWithRing(htmlContent, range) {
            if (!funcEngin.ringBridge)
                throw new Error('RingScript bridge not available');
            await funcEngin.ringBridge.boot();

            const text = String(htmlContent).replace(/<[^>]+>/g, ' ').trim() || '(empty)';
            const esc = text.replace(/\\/g, '\\\\').replace(/"/g, '\\"').replace(/\n/g, ' ');
            const ringCode = `
                load "pdfgen.ring"
                cPDFFileName = "output.pdf"
                pdf = pdf_create(PDF_A4_WIDTH, PDF_A4_HEIGHT, [
                    :creator = "funcEngin",
                    :producer = "funcEngin",
                    :title = "Generated PDF",
                    :author = "funcEngin",
                    :subject = "Auto-generated",
                    :date = "Today"
                ])
                pdf_set_font(pdf, "${cfg.defaultFont || 'Times-Roman'}")
                pdf_append_page(pdf)
                pdf_add_text(pdf, NULL, "${esc}", 12, 50, 20, PDF_BLACK)
                pdf_save(pdf, cPDFFileName)
                pdf_destroy(pdf)
            `;
            const result = await funcEngin.ringBridge.run(ringCode, { cPDFFileName: 'output.pdf' });
            if (result && result['output.pdf']) {
                return new Blob([result['output.pdf']], { type: 'application/pdf' });
            }
            throw new Error('RingPDFGen produced no output');
        },

        async _generateWithJsPDF(htmlContent, range) {
            if (typeof window.jspdf === 'undefined')
                throw new Error('jsPDF not loaded');
            const { jsPDF } = window.jspdf;
            const doc = new jsPDF();
            const text = String(htmlContent).replace(/<[^>]+>/g, ' ').trim() || '(empty)';
            const lines = doc.splitTextToSize(text, 180);
            let y = 20;
            for (const line of lines) {
                if (y > 270) { doc.addPage(); y = 20; }
                doc.text(line, 15, y);
                y += 7;
            }
            return doc.output('blob');
        },

        async open({ url, container, range = null }) {
            if (!container) throw new Error('container required');
            const viewerBase = cfg.pdfjsViewer || 'https://mozilla.github.io/pdf.js/web/viewer.html';
            container.innerHTML = '';
            const iframe = document.createElement('iframe');
            iframe.src = `${viewerBase}?file=${encodeURIComponent(url)}`;
            iframe.style.cssText = 'width:100%;height:640px;border:1px solid #ccc;border-radius:8px';
            container.appendChild(iframe);
            return { viewer: iframe, url, range };
        },

        async extract(fileRecord, format = 'text') {
            if (typeof pdfjsLib === 'undefined')
                throw new Error('PDF.js not loaded');
            pdfjsLib.GlobalWorkerOptions.workerSrc = cfg.pdfjsWorker;
            const src = fileRecord.url || fileRecord.blob;
            const pdf = await pdfjsLib.getDocument(src).promise;
            const pages = [];
            for (let i = 1; i <= pdf.numPages; i++) {
                const page = await pdf.getPage(i);
                const content = await page.getTextContent();
                const text = content.items.map(it => it.str).join(' ');
                pages.push({ page: i, text });
            }
            const metadata = await pdf.getMetadata().catch(() => ({}));
            const result = {
                pages, text: pages.map(p => p.text).join('\n\n'),
                totalPages: pdf.numPages, metadata: metadata.info || {}
            };
            if (format === 'html') {
                result.html = pages.map(p =>
                    `<section data-page="${p.page}"><p>${p.text.replace(/\n/g, '</p><p>')}</p></section>`
                ).join('\n');
            }
            return result;
        },

        async preview(fileRecord, container) {
            return this.open({ url: fileRecord.url, container, range: fileRecord.range });
        }
    };

    funcEngin.registerModule('pdf', PDFModule);
    funcEngin.registerViewer('application/pdf', (rec, container) =>
        PDFModule.preview(rec, container));
})();
EOF

# ------------------------------------------------------------
# 13. modules/pdf/pdf.viewer.js
# ------------------------------------------------------------
cat > "${ROOT}/modules/pdf/pdf.viewer.js" << 'EOF'
// modules/pdf/pdf.viewer.js
(function () {
    'use strict';
    funcEngin.pdfViewer = {
        async renderDirect(url, container, { scale = 1.5 } = {}) {
            if (typeof pdfjsLib === 'undefined')
                throw new Error('PDF.js not loaded');
            pdfjsLib.GlobalWorkerOptions.workerSrc = funcEngin.pdfConfig.pdfjsWorker;
            const pdf = await pdfjsLib.getDocument(url).promise;
            container.innerHTML = '';
            for (let i = 1; i <= pdf.numPages; i++) {
                const page = await pdf.getPage(i);
                const viewport = page.getViewport({ scale });
                const canvas = document.createElement('canvas');
                canvas.width = viewport.width;
                canvas.height = viewport.height;
                canvas.style.cssText = 'display:block;margin:8px auto;max-width:100%';
                container.appendChild(canvas);
                await page.render({
                    canvasContext: canvas.getContext('2d'), viewport
                }).promise;
            }
            return { totalPages: pdf.numPages };
        }
    };
})();
EOF

# ------------------------------------------------------------
# 14. modules/pdf/pdf.extractor.js
# ------------------------------------------------------------
cat > "${ROOT}/modules/pdf/pdf.extractor.js" << 'EOF'
// modules/pdf/pdf.extractor.js
(function () {
    'use strict';
    funcEngin.pdfExtractor = {
        async toText(fileRecord) {
            return funcEngin.module('pdf').extract(fileRecord, 'text');
        },
        async toHTML(fileRecord) {
            return funcEngin.module('pdf').extract(fileRecord, 'html');
        },
        async quickText(url) {
            if (typeof pdfjsLib === 'undefined')
                throw new Error('PDF.js not loaded');
            pdfjsLib.GlobalWorkerOptions.workerSrc = funcEngin.pdfConfig.pdfjsWorker;
            const pdf = await pdfjsLib.getDocument(url).promise;
            let out = '';
            for (let i = 1; i <= pdf.numPages; i++) {
                const p = await pdf.getPage(i);
                const tc = await p.getTextContent();
                out += tc.items.map(x => x.str).join(' ') + '\n\n';
            }
            return out.trim();
        }
    };
})();
EOF

# ------------------------------------------------------------
# 15. modules/csv/csv.module.js
# ------------------------------------------------------------
cat > "${ROOT}/modules/csv/csv.module.js" << 'EOF'
// modules/csv/csv.module.js
(function () {
    'use strict';
    const CSVModule = {
        name: 'csv',
        version: '1.0.0',
        mimeTypes: ['text/csv'],
        capabilities: {
            create: true, extract: true,
            convert: true, preview: true
        },
        conversions: {
            'application/json': async function (rec) {
                const { data } = await this.extract(rec);
                const json = JSON.stringify(data, null, 2);
                const blob = new Blob([json], { type: 'application/json' });
                return {
                    blob, name: rec.name.replace(/\.csv$/i, '.json'),
                    mimeType: 'application/json',
                    url: URL.createObjectURL(blob), type: 'json'
                };
            }
        },

        async create({ data, name = 'data.csv' }) {
            let csv;
            if (Array.isArray(data) && data.length && typeof data[0] === 'object') {
                const headers = Object.keys(data[0]);
                csv = headers.join(',') + '\n' +
                    data.map(r => headers.map(h => this._esc(r[h])).join(',')).join('\n');
            } else if (Array.isArray(data)) {
                csv = data.map(r => r.map(v => this._esc(v)).join(',')).join('\n');
            } else {
                csv = String(data);
            }
            const blob = new Blob([csv], { type: 'text/csv' });
            return {
                blob, name, mimeType: 'text/csv',
                url: URL.createObjectURL(blob)
            };
        },

        async extract(fileRecord) {
            const text = await fileRecord.blob.text();
            const lines = text.split(/\r?\n/).filter(l => l.trim());
            if (!lines.length) return { headers: [], data: [], raw: text };
            const headers = this._splitLine(lines[0]);
            const data = lines.slice(1).map(l => {
                const vals = this._splitLine(l);
                const row = {};
                headers.forEach((h, i) => row[h] = vals[i] ?? '');
                return row;
            });
            return { headers, data, raw: text };
        },

        async preview(fileRecord, container) {
            const { headers, data } = await this.extract(fileRecord);
            container.innerHTML = `
                <table class="table table-sm table-striped">
                    <thead><tr>${headers.map(h => `<th>${this._escapeHTML(h)}</th>`).join('')}</tr></thead>
                    <tbody>${data.map(r =>
                        `<tr>${headers.map(h => `<td>${this._escapeHTML(r[h])}</td>`).join('')}</tr>`
                    ).join('')}</tbody>
                </table>`;
        },

        _esc(v) {
            const s = String(v ?? '');
            return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
        },
        _escapeHTML(s) {
            return String(s).replace(/[&<>"']/g, c => ({
                '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
            }[c]));
        },
        _splitLine(line) {
            const out = []; let cur = '', q = false;
            for (let i = 0; i < line.length; i++) {
                const c = line[i];
                if (c === '"') {
                    if (q && line[i + 1] === '"') { cur += '"'; i++; }
                    else q = !q;
                } else if (c === ',' && !q) { out.push(cur); cur = ''; }
                else cur += c;
            }
            out.push(cur);
            return out.map(v => v.trim());
        }
    };

    funcEngin.registerModule('csv', CSVModule);
    funcEngin.registerViewer('text/csv', (rec, c) => CSVModule.preview(rec, c));

    funcEngin.conversionGraph.registerEdge(
        'application/json', 'text/csv', 'csv',
        async (rec) => {
            const json = JSON.parse(await rec.blob.text());
            return CSVModule.create({
                data: json,
                name: rec.name.replace(/\.json$/i, '.csv')
            });
        }
    );
})();
EOF

# ------------------------------------------------------------
# 16. modules/ring/ast.js
# ------------------------------------------------------------
cat > "${ROOT}/modules/ring/ast.js" << 'EOF'
// modules/ring/ast.js
(function () {
    'use strict';
    const AST = {
        Program: (body) => ({ type: 'Program', body }),
        Assign: (target, value) => ({ type: 'Assign', target, value }),
        Call: (callee, args) => ({ type: 'Call', callee, args }),
        See: (value) => ({ type: 'See', value }),
        If: (test, consequent, alternate = null) =>
            ({ type: 'If', test, consequent, alternate }),
        While: (test, body) => ({ type: 'While', test, body }),
        For: (variable, start, end, body) =>
            ({ type: 'For', variable, start, end, body }),
        Func: (name, params, body) => ({ type: 'Func', name, params, body }),
        Return: (value) => ({ type: 'Return', value }),
        Load: (path) => ({ type: 'Load', path }),
        Ident: (name) => ({ type: 'Ident', name }),
        NumberLit: (value) => ({ type: 'NumberLit', value }),
        StringLit: (value) => ({ type: 'StringLit', value }),
        BoolLit: (value) => ({ type: 'BoolLit', value }),
        NullLit: () => ({ type: 'NullLit' }),
        Binary: (op, left, right) => ({ type: 'Binary', op, left, right }),
        Unary: (op, arg) => ({ type: 'Unary', op, arg }),
        Comment: (text) => ({ type: 'Comment', text }),
        ExprStatement: (expr) => ({ type: 'ExprStatement', expr }),
        Unknown: (raw) => ({ type: 'Unknown', raw })
    };
    window.funcEngin = window.funcEngin || {};
    funcEngin.RingAST = AST;
})();
EOF

# ------------------------------------------------------------
# 17. modules/ring/lexer.js — إضافة 'end' ككلمة مفتاحية
# ------------------------------------------------------------
cat > "${ROOT}/modules/ring/lexer.js" << 'EOF'
// modules/ring/lexer.js — v2.1 (added 'end' keyword)
(function () {
    'use strict';
    const KEYWORDS = new Set([
        'see', 'func', 'if', 'elseif', 'else', 'endif', 'end',
        'while', 'endwhile', 'for', 'to', 'next', 'return', 'load',
        'and', 'or', 'not', 'true', 'false', 'NULL'
    ]);

    function tokenize(src) {
        const tokens = [];
        let i = 0, line = 1, col = 1;
        while (i < src.length) {
            const c = src[i];
            if (c === ' ' || c === '\t' || c === '\r') { i++; col++; continue; }
            if (c === '\n') { line++; col = 1; i++; continue; }

            if (c === '#' || (c === '/' && src[i + 1] === '/')) {
                let t = '';
                while (i < src.length && src[i] !== '\n') t += src[i++];
                tokens.push({ type: 'COMMENT', value: t, line, col });
                continue;
            }

            if (c === '"' || c === "'") {
                const q = c; i++; col++;
                let s = '';
                while (i < src.length && src[i] !== q) {
                    if (src[i] === '\\') { s += src[i + 1]; i += 2; col += 2; }
                    else { s += src[i++]; col++; }
                }
                i++; col++;
                tokens.push({ type: 'STRING', value: s, line, col });
                continue;
            }

            if (/[0-9]/.test(c)) {
                let n = '';
                while (i < src.length && /[0-9.]/.test(src[i])) n += src[i++];
                tokens.push({ type: 'NUMBER', value: parseFloat(n), line, col });
                continue;
            }

            if (/[A-Za-z_]/.test(c)) {
                let id = '';
                while (i < src.length && /[A-Za-z0-9_]/.test(src[i])) id += src[i++];
                tokens.push({
                    type: KEYWORDS.has(id) ? 'KEYWORD' : 'IDENT',
                    value: id, line, col
                });
                continue;
            }

            const two = src.substr(i, 2);
            if (['==', '!=', '<=', '>=', '&&', '||'].includes(two)) {
                tokens.push({ type: 'OP', value: two, line, col });
                i += 2; col += 2; continue;
            }
            if ('+-*/%=<>!(),[]:'.includes(c)) {
                tokens.push({ type: 'OP', value: c, line, col });
                i++; col++; continue;
            }
            tokens.push({ type: 'UNKNOWN', value: c, line, col });
            i++; col++;
        }
        return tokens;
    }

    window.funcEngin = window.funcEngin || {};
    funcEngin.RingLexer = { tokenize };
})();
EOF

# ------------------------------------------------------------
# 18. modules/ring/parser.js
# ------------------------------------------------------------
cat > "${ROOT}/modules/ring/parser.js" << 'EOF'
// modules/ring/parser.js
(function () {
    'use strict';
    const A = () => funcEngin.RingAST;

    function parse(tokens) {
        let pos = 0;
        const peek = () => tokens[pos];
        const next = () => tokens[pos++];
        const atEnd = () => pos >= tokens.length;

        function skipTrivia() {
            while (!atEnd() && peek().type === 'COMMENT') next();
        }

        function parseProgram() {
            const body = [];
            while (!atEnd()) {
                skipTrivia();
                if (atEnd()) break;
                const stmt = parseStatement();
                if (stmt) body.push(stmt);
            }
            return A().Program(body);
        }

        function parseStatement() {
            skipTrivia();
            const t = peek();
            if (!t) return null;
            if (t.type === 'KEYWORD') {
                switch (t.value) {
                    case 'see': return parseSee();
                    case 'func': return parseFunc();
                    case 'if': return parseIf();
                    case 'while': return parseWhile();
                    case 'for': return parseFor();
                    case 'return': return parseReturn();
                    case 'load': return parseLoad();
                }
            }
            return parseExprOrAssign();
        }

        function parseSee() {
            next();
            return A().See(parseExpr());
        }

        function parseFunc() {
            next(); // func
            const name = next().value;
            const params = [];
            if (peek()?.value === '(') {
                next();
                while (!atEnd() && peek().value !== ')') {
                    params.push(next().value);
                    if (peek()?.value === ',') next();
                }
                if (peek()?.value === ')') next();
            }
            const body = [];
            while (!atEnd()) {
                skipTrivia();
                if (peek()?.type === 'KEYWORD' && peek().value === 'end') {
                    next(); break;
                }
                const s = parseStatement();
                if (s) body.push(s);
            }
            return A().Func(name, params, body);
        }

        function parseIf() {
            next(); // if
            const test = parseExpr();
            const consequent = [];
            while (!atEnd()) {
                skipTrivia();
                const k = peek();
                if (!k) break;
                if (k.type === 'KEYWORD' && ['elseif', 'else', 'endif'].includes(k.value)) break;
                const s = parseStatement();
                if (s) consequent.push(s);
            }
            let alternate = null;
            if (peek()?.value === 'elseif') {
                alternate = [parseIf()];
                return A().If(test, consequent, alternate);
            }
            if (peek()?.value === 'else') {
                next();
                alternate = [];
                while (!atEnd()) {
                    skipTrivia();
                    if (peek()?.value === 'endif') { next(); break; }
                    const s = parseStatement();
                    if (s) alternate.push(s);
                }
            } else if (peek()?.value === 'endif') {
                next();
            }
            return A().If(test, consequent, alternate);
        }

        function parseWhile() {
            next();
            const test = parseExpr();
            const body = [];
            while (!atEnd()) {
                skipTrivia();
                if (peek()?.type === 'KEYWORD' && peek().value === 'endwhile') {
                    next(); break;
                }
                const s = parseStatement();
                if (s) body.push(s);
            }
            return A().While(test, body);
        }

        function parseFor() {
            next(); // for
            const variable = next().value;
            if (peek()?.value === '=') next();
            const start = parseExpr();
            if (peek()?.value === 'to') next();
            const end = parseExpr();
            const body = [];
            while (!atEnd()) {
                skipTrivia();
                if (peek()?.type === 'KEYWORD' && peek().value === 'next') {
                    next(); break;
                }
                const s = parseStatement();
                if (s) body.push(s);
            }
            return A().For(variable, start, end, body);
        }

        function parseReturn() {
            next();
            return A().Return(parseExpr());
        }

        function parseLoad() {
            next();
            const t = next();
            return A().Load(t.value);
        }

        function parseExprOrAssign() {
            const expr = parseExpr();
            if (peek()?.type === 'OP' && peek().value === '=') {
                next();
                const value = parseExpr();
                return A().Assign(expr, value);
            }
            if (expr.type === 'Unknown') return expr;
            return A().ExprStatement(expr);
        }

        function parseExpr() { return parseOr(); }
        function parseOr() {
            let left = parseAnd();
            while (peek()?.value === 'or' || peek()?.value === '||') {
                next();
                left = A().Binary('||', left, parseAnd());
            }
            return left;
        }
        function parseAnd() {
            let left = parseComparison();
            while (peek()?.value === 'and' || peek()?.value === '&&') {
                next();
                left = A().Binary('&&', left, parseComparison());
            }
            return left;
        }
        function parseComparison() {
            let left = parseAdd();
            while (peek()?.type === 'OP' && ['==', '!=', '<', '>', '<=', '>='].includes(peek().value)) {
                const op = next().value;
                left = A().Binary(op, left, parseAdd());
            }
            return left;
        }
        function parseAdd() {
            let left = parseMul();
            while (peek()?.type === 'OP' && ['+', '-'].includes(peek().value)) {
                const op = next().value;
                left = A().Binary(op, left, parseMul());
            }
            return left;
        }
        function parseMul() {
            let left = parseUnary();
            while (peek()?.type === 'OP' && ['*', '/', '%'].includes(peek().value)) {
                const op = next().value;
                left = A().Binary(op, left, parseUnary());
            }
            return left;
        }
        function parseUnary() {
            if (peek()?.value === 'not' || peek()?.value === '!') {
                next();
                return A().Unary('!', parseUnary());
            }
            return parsePrimary();
        }
        function parsePrimary() {
            const t = peek();
            if (!t) return A().Unknown('EOF');
            if (t.type === 'NUMBER') { next(); return A().NumberLit(t.value); }
            if (t.type === 'STRING') { next(); return A().StringLit(t.value); }
            if (t.type === 'KEYWORD' && (t.value === 'true' || t.value === 'false')) {
                next(); return A().BoolLit(t.value === 'true');
            }
            if (t.type === 'KEYWORD' && t.value === 'NULL') {
                next(); return A().NullLit();
            }
            if (t.type === 'IDENT') {
                next();
                if (peek()?.value === '(') {
                    next();
                    const args = [];
                    while (!atEnd() && peek()?.value !== ')') {
                        args.push(parseExpr());
                        if (peek()?.value === ',') next();
                    }
                    if (peek()?.value === ')') next();
                    return A().Call(A().Ident(t.value), args);
                }
                return A().Ident(t.value);
            }
            if (t.value === '(') {
                next();
                const e = parseExpr();
                if (peek()?.value === ')') next();
                return e;
            }
            next();
            return A().Unknown(t.value);
        }

        return parseProgram();
    }

    window.funcEngin = window.funcEngin || {};
    funcEngin.RingParser = { parse };
})();
EOF

# ------------------------------------------------------------
# 19. modules/ring/jsGenerator.js — نسخة احترافية
# ------------------------------------------------------------
cat > "${ROOT}/modules/ring/jsGenerator.js" << 'EOF'
// modules/ring/jsGenerator.js — v2.1
// ✨ تحسينات: indentation, let التلقائي، أقواس ذكية، ناتج نظيف
(function () {
    'use strict';

    const PREC = {
        '||': 1, '&&': 2,
        '==': 3, '!=': 3,
        '<': 4, '>': 4, '<=': 4, '>=': 4,
        '+': 5, '-': 5,
        '*': 6, '/': 6, '%': 6
    };

    function generate(node, ctx = { declared: new Set(), level: 0 }) {
        if (!node) return '';
        const ind = '  '.repeat(ctx.level);

        switch (node.type) {
            case 'Program':
                return node.body.map(n => generate(n, ctx)).filter(Boolean).join('\n');

            case 'Comment':
                return `${ind}// ${node.text}`;

            case 'Assign': {
                const name = node.target.name;
                const value = generate(node.value, ctx);
                if (node.target.type === 'Ident' && !ctx.declared.has(name)) {
                    ctx.declared.add(name);
                    return `${ind}let ${name} = ${value};`;
                }
                return `${ind}${generate(node.target, ctx)} = ${value};`;
            }

            case 'ExprStatement':
                return `${ind}${generate(node.expr, ctx)};`;

            case 'See':
                return `${ind}console.log(${generate(node.value, ctx)});`;

            case 'Call': {
                const args = node.args.map(a => generate(a, ctx)).join(', ');
                return `${generate(node.callee, ctx)}(${args})`;
            }

            case 'Ident':     return node.name;
            case 'NumberLit': return String(node.value);
            case 'StringLit': return JSON.stringify(node.value);
            case 'BoolLit':   return node.value ? 'true' : 'false';
            case 'NullLit':   return 'null';

            case 'Binary': {
                const myPrec = PREC[node.op] || 5;
                let ls = generate(node.left, ctx);
                let rs = generate(node.right, ctx);
                if (node.left.type === 'Binary' && (PREC[node.left.op] || 5) < myPrec)
                    ls = `(${ls})`;
                if (node.right.type === 'Binary' && (PREC[node.right.op] || 5) <= myPrec)
                    rs = `(${rs})`;
                return `${ls} ${node.op} ${rs}`;
            }

            case 'Unary':
                return `${node.op}${generate(node.arg, ctx)}`;

            case 'If': {
                const test = generate(node.test, ctx);
                const bodyCtx = { ...ctx, level: ctx.level + 1 };
                const body = node.consequent.map(n => generate(n, bodyCtx)).filter(Boolean).join('\n');
                let out = `${ind}if (${test}) {\n${body}\n${ind}}`;
                if (node.alternate) {
                    const altBody = node.alternate.map(n => generate(n, bodyCtx)).filter(Boolean).join('\n');
                    out += ` else {\n${altBody}\n${ind}}`;
                }
                return out;
            }

            case 'While': {
                const test = generate(node.test, ctx);
                const bodyCtx = { ...ctx, level: ctx.level + 1 };
                const body = node.body.map(n => generate(n, bodyCtx)).filter(Boolean).join('\n');
                return `${ind}while (${test}) {\n${body}\n${ind}}`;
            }

            case 'For': {
                const start = generate(node.start, ctx);
                const end = generate(node.end, ctx);
                const bodyCtx = { ...ctx, level: ctx.level + 1 };
                const body = node.body.map(n => generate(n, bodyCtx)).filter(Boolean).join('\n');
                return `${ind}for (let ${node.variable} = ${start}; ${node.variable} <= ${end}; ${node.variable}++) {\n${body}\n${ind}}`;
            }

            case 'Func': {
                const bodyCtx = {
                    declared: new Set([...ctx.declared, ...node.params]),
                    level: ctx.level + 1
                };
                const body = node.body.map(n => generate(n, bodyCtx)).filter(Boolean).join('\n');
                return `${ind}function ${node.name}(${node.params.join(', ')}) {\n${body}\n${ind}}`;
            }

            case 'Return':
                return `${ind}return ${generate(node.value, ctx)};`;

            case 'Load':
                return `${ind}// load ${node.path}`;

            case 'Unknown':
                return `${ind}/* unknown: ${node.raw} */`;

            default:
                return `${ind}/* unhandled: ${node.type} */`;
        }
    }

    window.funcEngin = window.funcEngin || {};
    funcEngin.RingJSGenerator = { generate };
})();
EOF

# ------------------------------------------------------------
# 20. modules/ring/ring.module.js
# ------------------------------------------------------------
cat > "${ROOT}/modules/ring/ring.module.js" << 'EOF'
// modules/ring/ring.module.js
(function () {
    'use strict';

    /* ===== Ring → JavaScript ===== */
    function ringToJS(source) {
        const tokens = funcEngin.RingLexer.tokenize(source);
        const ast = funcEngin.RingParser.parse(tokens);
        const js = funcEngin.RingJSGenerator.generate(ast);
        return { source: js, ast };
    }

    /* ===== JavaScript → Ring (heuristic) ===== */
    function jsToRing(source) {
        const warnings = [];
        const lines = source.split('\n');
        const out = [];
        let blockStack = [];

        for (let raw of lines) {
            let line = raw.trim();
            if (!line) { out.push(''); continue; }
            if (line.startsWith('//')) { out.push(line); continue; }

            // Re-indent: strip leading spaces for processing
            // console.log → see
            line = line.replace(/console\.log\s*\((.+?)\)\s*;?$/, 'see $1');
            // function name(params) { → func name(params)
            line = line.replace(
                /^function\s+(\w+)\s*\(([^)]*)\)\s*\{$/,
                (m, name, params) => `func ${name}(${params})`
            );
            // let/const/var
            line = line.replace(/^(let|const|var)\s+/, '');
            // strip semicolons
            line = line.replace(/;\s*$/, '');
            // if (x) { → if x
            line = line.replace(/^if\s*\((.+)\)\s*\{$/, (m, t) => {
                blockStack.push('endif');
                return `if ${t}`;
            });
            line = line.replace(/^\}\s*else\s+if\s*\((.+)\)\s*\{$/, (m, t) => `elseif ${t}`);
            line = line.replace(/^\}\s*else\s*\{$/, 'else');
            // for (let i = 0; i < n; i++) { → for i=0 to n-1
            const fm = line.match(/^for\s*\(\s*(?:let|var)\s+(\w+)\s*=\s*(\d+)\s*;\s*\1\s*<\s*(\w+|\d+)\s*;\s*\1\+\+\s*\)\s*\{$/);
            if (fm) {
                blockStack.push('next');
                const [, v, s, e] = fm;
                const end = /^\d+$/.test(e) ? `(${e})-1` : e;
                line = `for ${v}=${s} to ${end}`;
            }
            // while (x) { → while x
            line = line.replace(/^while\s*\((.+)\)\s*\{$/, (m, t) => {
                blockStack.push('endwhile');
                return `while ${t}`;
            });
            // return x; → return x
            line = line.replace(/^return\s+(.+?);?$/, 'return $1');
            // operators
            line = line
                .replace(/&&/g, 'and').replace(/\|\|/g, 'or')
                .replace(/===/g, '=').replace(/!==/g, '!=')
                .replace(/\bnull\b/g, 'NULL');
            // standalone } → pop
            if (line === '}') {
                line = blockStack.pop() || 'endif';
            }
            out.push(line);
        }
        while (blockStack.length) out.push(blockStack.pop());
        if (lines.some(l => l.includes('=>')))
            warnings.push('Arrow functions (=>) not supported in this heuristic converter');
        return { source: out.join('\n'), warnings };
    }

    /* ===== Module Definition ===== */
    const RingModule = {
        name: 'ring',
        version: '2.1.0',
        mimeTypes: ['text/x-ring'],
        capabilities: {
            create: true, extract: true, convert: true
        },
        conversions: {
            'application/javascript': async function (rec) {
                const src = await rec.blob.text();
                const { source, warnings } = ringToJS(src);
                const blob = new Blob([source], { type: 'application/javascript' });
                return {
                    blob, name: rec.name.replace(/\.ring$/i, '.js'),
                    mimeType: 'application/javascript',
                    url: URL.createObjectURL(blob), type: 'js', warnings
                };
            }
        },
        async create({ data, name = 'output.js' }) {
            const src = typeof data === 'string' ? data : await data.text();
            const { source, warnings } = ringToJS(src);
            const blob = new Blob([source], { type: 'application/javascript' });
            return {
                blob, name, mimeType: 'application/javascript',
                url: URL.createObjectURL(blob), warnings
            };
        },
        async extract(fileRecord) {
            return ringToJS(await fileRecord.blob.text());
        }
    };

    funcEngin.registerModule('ring', RingModule);

    /* ===== Reverse Edge: JS → Ring ===== */
    funcEngin.conversionGraph.registerEdge(
        'application/javascript', 'text/x-ring', 'ring',
        async (rec) => {
            const src = await rec.blob.text();
            const { source, warnings } = jsToRing(src);
            const blob = new Blob([source], { type: 'text/x-ring' });
            return {
                blob, name: rec.name.replace(/\.js$/i, '.ring'),
                mimeType: 'text/x-ring',
                url: URL.createObjectURL(blob), type: 'ring', warnings
            };
        }
    );

    funcEngin.ringCompiler = { ringToJS, jsToRing };
})();
EOF

# ------------------------------------------------------------
# 21. css/funcEngin.css
# ------------------------------------------------------------
cat > "${ROOT}/css/funcEngin.css" << 'EOF'
/* css/funcEngin.css */
body { background: #f5f7fa; padding: 20px; font-family: system-ui, -apple-system, sans-serif; }
.card { margin-bottom: 20px; border-radius: 10px; box-shadow: 0 2px 8px rgba(0,0,0,.06); }
.card-header { border-radius: 10px 10px 0 0 !important; }
#viewerContainer { min-height: 200px; border: 1px dashed #ccc; border-radius: 8px; padding: 10px; background: #fff; }
.log-box { max-height: 200px; overflow-y: auto; background: #1e1e1e; color: #d4d4d4; padding: 10px; border-radius: 6px; font-family: 'Courier New', monospace; font-size: .85rem; white-space: pre-wrap; direction: ltr; text-align: left; }
.module-badge { display: inline-block; padding: 4px 10px; border-radius: 12px; font-size: .85rem; margin: 2px; }
.badge-pdf { background: #dc3545; color: #fff; }
.badge-csv { background: #198754; color: #fff; }
.badge-ring { background: #6f42c1; color: #fff; }
.ring-editor { min-height: 200px; font-family: 'Courier New', monospace; font-size: .9rem; direction: ltr; text-align: left; }
EOF

# ------------------------------------------------------------
# 22. js/app.js
# ------------------------------------------------------------
cat > "${ROOT}/js/app.js" << 'EOF'
// js/app.js — واجهة الاختبار
(function () {
    'use strict';

    const logEl = document.getElementById('eventLog');
    function log(event, payload) {
        if (!logEl) return;
        const t = new Date().toLocaleTimeString();
        const p = typeof payload === 'object' ? JSON.stringify(payload) : payload;
        logEl.innerHTML += `<div>[${t}] ${event} → ${p}</div>`;
        logEl.scrollTop = logEl.scrollHeight;
    }

    funcEngin.on('file:created', f => log('file:created', { id: f.id, name: f.name }));
    funcEngin.on('file:loaded', f => log('file:loaded', { url: f.url }));
    funcEngin.on('file:downloaded', f => log('file:downloaded', { name: f.name }));
    funcEngin.on('file:error', e => log('file:error', e));
    funcEngin.on('convert:step', s => log('convert:step', s));
    funcEngin.on('convert:completed', c => log('convert:completed', c));

    /* ===== PDF Create ===== */
    let lastPdf = null;
    document.getElementById('btnCreatePdf')?.addEventListener('click', async () => {
        const content = document.getElementById('pdfContent').value;
        const name = document.getElementById('pdfName').value || 'document.pdf';
        const start = document.getElementById('rangeStart').value;
        const end = document.getElementById('rangeEnd').value;
        const range = (start && end)
            ? funcEngin.range.create({ start: +start, end: +end, type: 'pages' })
            : null;

        try {
            lastPdf = await funcEngin.create({
                type: 'pdf', name, data: content, range
            });
            document.getElementById('btnPreviewPdf').disabled = false;
            document.getElementById('btnDownloadPdf').disabled = false;
            refreshFileList();
        } catch (e) {
            log('error', { message: e.message });
            alert('فشل إنشاء PDF: ' + e.message);
        }
    });

    document.getElementById('btnPreviewPdf')?.addEventListener('click', async () => {
        if (!lastPdf) return;
        try {
            await funcEngin.preview(lastPdf, document.getElementById('viewerContainer'));
        } catch (e) { log('error', { message: e.message }); }
    });

    document.getElementById('btnDownloadPdf')?.addEventListener('click', () => {
        if (lastPdf) funcEngin.download(lastPdf);
    });

    /* ===== File List & Conversion ===== */
    function refreshFileList() {
        const sel = document.getElementById('convertSource');
        if (!sel) return;
        const files = funcEngin.files.list();
        sel.innerHTML = files.map(f =>
            `<option value="${f.id}">${f.name} (${f.type})</option>`
        ).join('');
    }
    window.refreshFileList = refreshFileList;

    document.getElementById('btnConvert')?.addEventListener('click', async () => {
        const id = document.getElementById('convertSource').value;
        const target = document.getElementById('convertTarget').value;
        const src = funcEngin.files.get(id);
        if (!src) return alert('اختر ملفًا');
        const out = document.getElementById('convertOutput');
        try {
            const result = await funcEngin.convert(src, target);
            const text = result.blob ? (await result.blob.text()).slice(0, 5000) : 'OK';
            out.textContent = text;
            refreshFileList();
        } catch (e) {
            out.textContent = 'ERROR: ' + e.message;
        }
    });

    /* ===== CSV Demo ===== */
    document.getElementById('btnCreateCsv')?.addEventListener('click', async () => {
        const data = [
            { name: 'Alice', age: 30, city: 'Cairo' },
            { name: 'Bob', age: 25, city: 'Alex' }
        ];
        try {
            const rec = await funcEngin.create({
                type: 'csv', name: 'demo.csv', data
            });
            await funcEngin.preview(rec, document.getElementById('csvPreview'));
            refreshFileList();
        } catch (e) { log('error', { message: e.message }); }
    });

    /* ===== Ring Compiler ===== */
    document.getElementById('btnCompileRing')?.addEventListener('click', async () => {
        const code = document.getElementById('ringSource').value;
        try {
            const { source } = funcEngin.ringCompiler.ringToJS(code);
            document.getElementById('jsOutput').textContent = source;
            const blob = new Blob([code], { type: 'text/x-ring' });
            const rec = funcEngin.createFileRecord({
                name: 'demo.ring', type: 'ring',
                mimeType: 'text/x-ring', blob
            });
            const jsRec = await funcEngin.convert(rec, 'application/javascript');
            log('ring:compiled', { name: jsRec.name });
            refreshFileList();
        } catch (e) {
            document.getElementById('jsOutput').textContent = 'ERROR: ' + e.message;
        }
    });

    document.getElementById('btnReverseRing')?.addEventListener('click', async () => {
        const js = document.getElementById('jsOutput').textContent;
        if (!js || js.startsWith('ERROR')) return alert('ولّد JS أولًا');
        try {
            const { source } = funcEngin.ringCompiler.jsToRing(js);
            document.getElementById('ringReverse').textContent = source;
        } catch (e) {
            document.getElementById('ringReverse').textContent = 'ERROR: ' + e.message;
        }
    });

    /* ===== Modules List ===== */
    window.addEventListener('DOMContentLoaded', () => {
        const el = document.getElementById('modulesList');
        if (el) {
            el.innerHTML = funcEngin.listModules().map(m => {
                const info = funcEngin.moduleInfo(m);
                const caps = Object.keys(info.capabilities).filter(c => info.capabilities[c]);
                return `<span class="module-badge badge-${m}">${m} v${info.version} (${caps.join(',')})</span>`;
            }).join(' ');
        }
    });
})();
EOF

# ------------------------------------------------------------
# 23. index.html
# ------------------------------------------------------------
cat > "${ROOT}/index.html" << 'EOF'
<!DOCTYPE html>
<html lang="ar" dir="rtl">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>funcEngin v2.1 — Universal Function Engine</title>
<link href="https://cdn.jsdelivr.net/npm/bootstrap@5.3.0/dist/css/bootstrap.min.css" rel="stylesheet">
<link href="css/funcEngin.css" rel="stylesheet">
<script src="https://cdnjs.cloudflare.com/ajax/libs/pdf.js/3.11.174/pdf.min.js"></script>
<script src="https://cdnjs.cloudflare.com/ajax/libs/jspdf/2.5.1/jspdf.umd.min.js"></script>
</head>
<body>
<div class="container">
    <h1 class="text-center mb-3">funcEngin v2.1</h1>
    <p class="text-center text-muted">Universal Function Engine — PDF · CSV · Ring</p>

    <div class="text-center mb-4">
        <strong>Modules:</strong> <span id="modulesList"></span>
    </div>

    <!-- PDF Create -->
    <div class="card">
        <div class="card-header bg-primary text-white">
            <h5 class="mb-0">📄 PDF Module — Create</h5>
        </div>
        <div class="card-body">
            <div class="mb-3">
                <label class="form-label">محتوى PDF</label>
                <textarea id="pdfContent" class="form-control" rows="4"><h1>Hello from funcEngin</h1><p>Generated with RingPDFGen or jsPDF fallback.</p></textarea>
            </div>
            <div class="row mb-3">
                <div class="col-md-6">
                    <label class="form-label">اسم الملف</label>
                    <input id="pdfName" class="form-control" value="document.pdf">
                </div>
                <div class="col-md-6">
                    <label class="form-label">نطاق الصفحات</label>
                    <div class="input-group">
                        <input type="number" id="rangeStart" class="form-control" placeholder="من" min="1">
                        <input type="number" id="rangeEnd" class="form-control" placeholder="إلى" min="1">
                    </div>
                </div>
            </div>
            <div class="d-flex gap-2">
                <button id="btnCreatePdf" class="btn btn-success">إنشاء PDF</button>
                <button id="btnPreviewPdf" class="btn btn-info" disabled>معاينة</button>
                <button id="btnDownloadPdf" class="btn btn-warning" disabled>تحميل</button>
            </div>
        </div>
    </div>

    <!-- Viewer -->
    <div class="card">
        <div class="card-header bg-secondary text-white">
            <h5 class="mb-0">👁️ Viewer</h5>
        </div>
        <div class="card-body">
            <div id="viewerContainer"></div>
        </div>
    </div>

    <!-- CSV Demo -->
    <div class="card">
        <div class="card-header bg-success text-white">
            <h5 class="mb-0">📊 CSV Module (Plugin Demo)</h5>
        </div>
        <div class="card-body">
            <button id="btnCreateCsv" class="btn btn-success mb-2">إنشاء CSV تجريبي</button>
            <div id="csvPreview"></div>
        </div>
    </div>

    <!-- Ring Compiler -->
    <div class="card">
        <div class="card-header" style="background:#6f42c1;color:#fff">
            <h5 class="mb-0">🔮 Ring ↔ JavaScript</h5>
        </div>
        <div class="card-body">
            <div class="row g-3">
                <div class="col-md-6">
                    <label class="form-label">Ring Source</label>
                    <textarea id="ringSource" class="form-control ring-editor" rows="10">
see "Hello from Ring!"
x = 10
if x > 5
    see "Greater than 5"
endif
func greet(name)
    see "Hi, " + name
end
greet("World")
                    </textarea>
                </div>
                <div class="col-md-6">
                    <label class="form-label">JavaScript Output</label>
                    <pre id="jsOutput" class="log-box" style="height:200px"></pre>
                </div>
            </div>
            <div class="d-flex gap-2 mt-2">
                <button id="btnCompileRing" class="btn btn-primary">Compile Ring → JS</button>
                <button id="btnReverseRing" class="btn btn-outline-secondary">Reverse JS → Ring</button>
            </div>
            <div class="mt-3">
                <label class="form-label">Reverse Ring (from JS)</label>
                <pre id="ringReverse" class="log-box"></pre>
            </div>
        </div>
    </div>

    <!-- Reverse Conversion -->
    <div class="card">
        <div class="card-header bg-info text-white">
            <h5 class="mb-0">🔄 Reverse Conversion (Graph)</h5>
        </div>
        <div class="card-body">
            <div class="row g-3">
                <div class="col-md-4">
                    <label class="form-label">ملف موجود</label>
                    <select id="convertSource" class="form-select"></select>
                </div>
                <div class="col-md-4">
                    <label class="form-label">إلى صيغة</label>
                    <select id="convertTarget" class="form-select">
                        <option value="text/plain">Text</option>
                        <option value="text/html">HTML</option>
                        <option value="application/json">JSON</option>
                        <option value="text/csv">CSV</option>
                        <option value="application/javascript">JavaScript</option>
                        <option value="text/x-ring">Ring</option>
                    </select>
                </div>
                <div class="col-md-4">
                    <label class="form-label">&nbsp;</label>
                    <button id="btnConvert" class="btn btn-primary w-100">تحويل</button>
                </div>
            </div>
            <pre id="convertOutput" class="log-box mt-3"></pre>
        </div>
    </div>

    <!-- Event Log -->
    <div class="card">
        <div class="card-header bg-dark text-white">
            <h5 class="mb-0">📋 Event Log</h5>
        </div>
        <div class="card-body">
            <div id="eventLog" class="log-box"></div>
        </div>
    </div>
</div>

<!-- Scripts: order matters! -->
<script src="core/moduleContract.js"></script>
<script src="core/conversionGraph.js"></script>
<script src="core/funcEngin.js"></script>
<script src="core/moduleManager.js"></script>
<script src="core/fileManager.js"></script>
<script src="core/rangeManager.js"></script>
<script src="core/viewerManager.js"></script>
<script src="core/eventManager.js"></script>
<script src="runtime/ring-bridge.js"></script>

<script src="modules/pdf/pdf.config.js"></script>
<script src="modules/pdf/pdf.module.js"></script>
<script src="modules/pdf/pdf.viewer.js"></script>
<script src="modules/pdf/pdf.extractor.js"></script>

<script src="modules/csv/csv.module.js"></script>

<script src="modules/ring/ast.js"></script>
<script src="modules/ring/lexer.js"></script>
<script src="modules/ring/parser.js"></script>
<script src="modules/ring/jsGenerator.js"></script>
<script src="modules/ring/ring.module.js"></script>

<script src="js/app.js"></script>
</body>
</html>
EOF

# ------------------------------------------------------------
# 24. README.md
# ------------------------------------------------------------
cat > "${ROOT}/README.md" << 'EOF'
# funcEngin v2.1

> Universal Function Engine — إطار عمل قابل للتوسع لإدارة وتوليد وتحويل الملفات ولغات البرمجة.

## التشغيل السريع

```bash
cd funcEngin
python3 -m http.server 8080
# ثم افتح http://localhost:8080
