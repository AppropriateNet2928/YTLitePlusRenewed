const http = require("http");
const fs = require("fs");
const path = require("path");

const PORT = process.env.PORT || 3000;
const ROOT = __dirname;

const mimeTypes = {
    ".html": "text/html; charset=utf-8",
    ".css": "text/css; charset=utf-8",
    ".js": "text/javascript; charset=utf-8",
    ".json": "application/json; charset=utf-8",
    ".svg": "image/svg+xml",
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".ico": "image/x-icon"
};

const server = http.createServer((req, res) => {
    let pathname;

    try {
        pathname = decodeURIComponent(new URL(req.url, "http://localhost").pathname);
    } catch {
        res.writeHead(400);
        return res.end("Bad Request");
    }

    if (pathname === "/") pathname = "/index.html";

    const filePath = path.resolve(ROOT, "." + pathname);

    if (!filePath.startsWith(ROOT + path.sep)) {
        res.writeHead(403);
        return res.end("Forbidden");
    }

    fs.readFile(filePath, (error, content) => {
        if (error) {
            res.writeHead(error.code === "ENOENT" ? 404 : 500);
            return res.end(error.code === "ENOENT" ? "Not Found" : "Server Error");
        }

        const contentType = mimeTypes[path.extname(filePath)] || "application/octet-stream";

        res.writeHead(200, {
            "Content-Type": contentType,
            "X-Content-Type-Options": "nosniff"
        });
        res.end(content);
    });
});

server.listen(PORT, "0.0.0.0", () => {
    console.log("");
    console.log("YTLitePlusRenewed is running!");
    console.log(`Local: http://localhost:${PORT}`);
    console.log(`Directory: ${ROOT}`);
    console.log("");
    console.log("Keep this Terminal window open.");
});

server.on("error", error => {
    console.error("Server error:", error.message);
    process.exit(1);
});
