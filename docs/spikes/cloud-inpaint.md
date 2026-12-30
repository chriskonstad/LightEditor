# Spike: cloud inpainting with the user's own account

**Question:** which cloud services could make Remove and Heal fills better, used with the user's own account or key and no server of ours (`docs/INTEGRATIONS.md`)?

**Answer so far** (desk research, 2026-12-29; the trial below hasn't reached a cloud service yet):
- Google's Gemini API (Nano Banana 3) is the best fit, with an API key the user pastes in. After it, Recraft, fal.ai and Ideogram.
- No service lets users sign in with their own account, bills them, and takes a mask.
- Results can't be regenerated, so each result is stored in the edit (maintainer decision, 2026-12-29).
- Google's terms raise a question that needs an answer before shipping.

The research looked at the documentation as of late December 2026; prices and models change quickly. The deciding claims were checked against the pages themselves: Google's terms and mask editing, BFL's training clause, and Stability's shutdown.

## Constraints

- **Credentials:** the user's own account or API key, used straight from the device. No proxy of ours, no key of ours, and no client secret in the app.
- **Optional:** the on-device LaMa and LaMa + diffusion engines stay. A service is another engine.
- **What's sent:** the area around the mask, for example a 1024 to 2048 px crop and its mask, never the whole RAW. The result is composited back at full size with our own mask.

## Candidates with a real mask

| Service | Sign-in | Mask | Removal / replacement | About $ per edit | Trains on inputs | Seed |
| --- | --- | --- | --- | --- | --- | --- |
| Gemini API, Nano Banana 3 | Key from AI Studio on a billed project (no free tier) | Hard: unmasked pixels kept | Both, by prompt | 0.04–0.06 at 2K | No (paid tier); send `store: false` | Field exists; may not affect images |
| Recraft `eraseRegion` / `inpaint` | Key, prepaid | Gray, white = change | Erase removes; inpaint replaces (older model) | 0.002 erase, 0.04 inpaint | No; per-request zero retention | Erase: none |
| fal.ai: Bria Eraser, FLUX.1 Fill [pro] | Key, pay as you go | Yes | Eraser removes; Fill replaces | 0.04–0.20 | Not licensed for it; storage off with `X-Fal-Store-IO: 0` | Fill only |
| Ideogram: Remove Objects, Precise Edit 4.5 | Key, prepaid | Yes (white removes; black edits for Precise Edit) | Both | about 0.03–0.06 | Only flagged content | Yes |
| OpenAI image edits (gpt-image-2.6) | Key; the organization must verify an ID | Guidance only, as alpha | Both | 0.03–0.06 at 1024² | No; abuse logs kept 30 days | No |
| Replicate, LaMa | Key | Yes | Removal | under 0.01 | Deleted after 1 h | Deterministic |
| Bedrock: Stability Erase, Inpaint | AWS account; Bedrock API key | Yes | Both | 0.07 | No | Yes |
| Black Forest Labs (FLUX Erase, FLUX 3.1) | Key | Yes | Both | 0.04–0.06 | **Yes, perpetual licence, no opt-out** | Fill only |

Notes:
- **Ideogram:** its API terms require "Powered by Ideogram" attribution and forbid giving third parties access, so bring-your-own-key use needs its yes.
- **Bedrock:** Stability's models there are legacy, US only, and shut down on 2027-05-09.
- **Leonardo:** also takes a mask, but only on older SDXL-era models with a 1536 px cap.

Prompt-only edits, with no mask (we'd still composite with our own mask, but the model may change the whole crop):
- **Meta:** Muse Image 2 on the Meta Model API (`/v1/images/edits`), $0.01. The Llama API has no image output, and Emu Edit has no API.
- **xAI:** Grok Imagine (`grok-imagine-image-2.0`), $0.04.
- **Alibaba:** Qwen-Image Edit; the weights are open, Apache-2.0.
- **Microsoft:** MAI-Image, through your own Azure deployment.
- **ByteDance:** Seedream 5 marks a region with box or point coordinates in the prompt.
- **Runway** and **Luma.**

Ruled out:
- **Adobe Firefly:** enterprise only, with a client secret.
- **Stability AI's own API:** retired on 2026-12-10.
- **Vertex AI Imagen:** shut down in August 2026.
- **Amazon Nova Canvas:** end of life since 2026-09-30.
- **Clipdrop:** no self-serve pricing.
- **Photoroom:** $0.10 per edit on a subscription plan.
- **Midjourney:** no API.
- **Mistral:** generates through a third party only.
- **OpenRouter:** it has the sign-in we'd want (OAuth with PKCE, billed to the user), but no mask.
- **Apple:** Photos' Clean Up isn't open to other apps.
- **Claude:** can't generate or edit images.

Sources:
- Google: [terms](https://aistudio.google.com/docs/terms), [image generation](https://aistudio.google.com/docs/image-generation), [pricing](https://aistudio.google.com/docs/pricing)
- OpenAI: [image edit](https://developers.openai.com/api/reference/resources/images/methods/edit), [your data](https://developers.openai.com/api/docs/guides/your-data)
- Recraft: [API](https://www.recraft.ai/docs/api-reference/agents.md), [data use](https://www.recraft.ai/docs/trust-and-security/data-use-and-model-training.md)
- Ideogram: [masked edits](https://developer.ideogram.ai/v2/ideogram-api/masked-edits.md), [API terms](https://ideogram.ai/legal/api-tos)
- fal: [terms](https://fal.ai/terms), [retention](https://fal.ai/docs/documentation/model-apis/data-retention)
- AWS: [Bedrock Stability](https://docs.aws.amazon.com/bedrock/latest/userguide/stable-image-services.md), [Nova Canvas](https://docs.aws.amazon.com/bedrock/latest/userguide/model-card-amazon-nova-canvas.md)
- Meta: [Muse Image](https://dev.meta.ai/docs/muse-image.md)
- xAI: [images](https://docs.grok.com/developers/rest-api-reference/inference/images.md)
- Black Forest Labs: [API terms](https://bfl.ai/legal/flux-api-service-terms)
- Stability: [release notes](https://docs.stability.ai/release-notes)
- OpenRouter: [OAuth](https://openrouter.ai/docs/guides/overview/auth/oauth)
- Anthropic: [Claude vision](https://platform.claude.com/docs/en/build-with-claude/vision)

## What shapes the design

1. **Sign-in is a pasted key.** Google's OAuth path for the Gemini API is documented "for testing", and the user would still need a Cloud project with billing. So "Sign in with Google" doesn't work yet. A pasted key, with a short guide to getting one, does.
2. **Terms.**
   - **Google:** the Gemini API terms say users must be 18 or older, apps must not be "likely to be accessed by" anyone under 18, and the API is "for professional or business purposes, not for consumer use". An age gate covers the first two points but not the third, so ask Google before shipping.
   - **fal:** a customer "will not expose any of the Services APIs directly to any End Users".
   - **Ideogram:** requires attribution and forbids giving third parties access.
   - **Black Forest Labs:** trains on inputs, so its own API is out.
3. **Results are stored in the edit** (decided). Gemini and OpenAI take no effective seed, and models retire within one to two years: Imagen, Nova Canvas, Stability's API and `gpt-image-1` all went in 2026. So the patch goes in the edit, with service, model and prompt kept as a record only (`docs/INTEGRATIONS.md`, Services).
4. **Patches come back as 8-bit sRGB.** No service returns 16-bit. We composite them with our own mask and match tone at the seam.
5. **App Review 5.1.2(i)** (November 2025): the user must agree before personal data goes to a third-party AI. Show a consent screen per service naming it, what's sent, and a link to its terms.
6. **Content filters.** Gemini filters people and children, with reported false positives on ordinary edits. Travel photos are full of people, so measure how often it refuses.

## Trial

`Spikes/CloudInpaint/trial.py` cuts six cases from the repo's own photos (`Fixtures/`):
- a railing and a sign on a street;
- the sign replaced with a potted plant (a prompt edit);
- a runner in a crowd;
- a runner at the edge of the frame;
- a person in a blurred background.

For each case it:
1. sends a 2048 px JPEG crop and a PNG mask, as the app would;
2. fills it on the device with LaMa at 1024, as Remove's LaMa engine does (`lama.swift`);
3. with `--key-file`, fills it with Gemini's hard-mask edit (`store: false`);
4. composites each fill back at the crop's full size;
5. measures how much Gemini changed the pixels outside the mask.

Results go to `build/cloud-inpaint/`: `sheet.jpg` and `results.json`.

```sh
python3 Spikes/CloudInpaint/trial.py --key-file <file with a paid-tier Gemini key>
```

So far, without a key:
- LaMa alone takes 1.4 to 3 s per crop on an M4 Pro, model loading included, and smears every large area: people become gray-blue blurs, the railing a soft gray block. That's why Remove's default runs diffusion over LaMa (`diffusion-inpaint.md`).
- The cloud column waits on a key.

## Still to try

1. **Nano Banana 3 on the trial cases at 1K and 2K:**
   - Are unmasked pixels identical?
   - Is removal clean, compared with LaMa + diffusion on the same spots?
   - How long does each take at each thinking level?
2. **Recraft `eraseRegion`** (cheap, zero retention), **fal**, and **Ideogram**, on the same cases.
3. **Refusals:** how often each refuses photos with people or children in them.
4. **Compositing:** does an 8-bit patch blend into the RGBA16F pipeline without a seam or color shift? Which crop do we send: the neutral render or the graded one?
5. **Storage:** how big can a stored patch be?
   - Photos adjustment data: is there a size limit, and does a 1 to 2 MB edit slow iCloud Photos or reading it back?
   - Sidecars: no limit.
   - Immich metadata: limited by its 10 MB request body.
6. **Terms:** ask Google, fal and Ideogram whether a consumer using their own key in someone else's app is allowed.
7. **App Review:** whether a per-service consent screen meets 5.1.2(i).
