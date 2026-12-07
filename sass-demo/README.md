# SmartTutor Sass UI demo

This is a small standalone Sass demonstration, not a replacement frontend. The main app remains Flutter.

The Sass source is `src/styles.scss`; it uses Sass variables, maps, mixins, loops, and nested selectors to style SmartTutor-themed buttons, tutor cards, typography, and form controls. The generated stylesheet is `dist/styles.css`.

## Build and preview

From this directory, install the Sass compiler and build:

```sh
npm install
npm run build
python -m http.server 8000
```

Open `http://localhost:8000` while the server is running. The HTML demo is `index.html`.
