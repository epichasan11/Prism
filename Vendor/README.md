# Vendor/

Drop the emulator core sources here and reference them from `project.yml`
(see `Prism/Core/README.md`).

```
Vendor/
├── citra/       # Citra or Azahar checkout (3DS)
├── sudachi/     # Sudachi / Ryujinx checkout (Switch)
└── MoltenVK/    # only if your Switch fork needs Vulkan on Metal
```

Nothing in this folder is required for Prism to build: without it the app runs,
imports ROMs, stores keys, and reports the missing core in the UI.
