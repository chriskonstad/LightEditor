# Spike: cloud inpainting with the user's own account

**Question:** which cloud services could make Remove and Heal fills better, used with the user's own account or key and no server of ours (`docs/INTEGRATIONS.md`)?

**Answer so far** (desk research, 2026-12-29; nothing tried yet):
- Two services are worth trying, both with an API key the user pastes in: Google's Gemini API (Nano Banana 3), and fal.ai (Bria Eraser and FLUX.1 Fill).
- No service lets users sign in with their own account, bills them, and takes a mask.
- No result can be regenerated on another device, so a result would have to be stored with the edit.
- Google's terms raise a question that needs an answer before shipping.

The research looked at the documentation as of late December 2026; prices and models change quickly. The deciding claims below were checked against the pages themselves: Google's terms and mask editing, BFL's training clause, and Stability's shutdown.

## Constraints

- **Credentials:** the user's own account or API key, used straight from the device. No proxy of ours, no key of ours, and no client secret in the app.
- **Optional:** the on-device LaMa and LaMa + diffusion engines stay. A service is another engine.
- **What's sent:** the area around the mask, for example a 1024 to 2048 px crop and its mask, never the whole RAW. The result is composited back at full size.

## Candidates

| Service | Sign-in | Hard mask | Removal / replacement | About $ per 2K edit | Trains on inputs | Seed |
| --- | --- | --- | --- | --- | --- | --- |
| Gemini API, Nano Banana 3 | Key from AI Studio on a billed project | Yes: unmasked pixels kept | Both, by prompt | 0.05 | No (paid tier) | No |
| fal.ai: Bria Eraser, FLUX.1 Fill [pro] | Key, pay as you go | Yes | Eraser removes; Fill replaces | 0.04–0.20 | Not licensed for it; storage off with `X-Fal-Store-IO: 0` | Fill only |
| OpenAI image edits (gpt-image-2.6) | Key; the organization must verify an ID | No: the mask is guidance only | Both | 0.05–0.20 | No; abuse logs kept 30 days | No |
| Replicate, LaMa | Key | Yes | Removal | under 0.01 | Deleted after 1 h | Deterministic |
| Black Forest Labs (FLUX Erase, FLUX 3.1) | Key | Yes | Both | 0.04–0.06 | **Yes, perpetual licence, no opt-out** | Fill only |

Ruled out:
- **Adobe Firefly:** enterprise only, with a client secret.
- **Stability AI:** retired its image APIs, including edit, on 2026-12-10; they live on only through Comfy.
- **Vertex AI Imagen:** shut down in August 2026, replaced by Nano Banana 3.
- **Clipdrop:** no self-serve pricing since Jasper bought it.
- **Photoroom:** $0.10 per edit on a subscription plan.
- **Apple:** no public API. Photos' Clean Up isn't open to other apps.
- **OpenRouter:** it has the sign-in we'd want, OAuth with PKCE that returns a key billed to the user, but its image API takes no mask.

Sources:
- Google: [terms](https://aistudio.google.com/docs/terms), [image generation](https://aistudio.google.com/docs/image-generation), [pricing](https://aistudio.google.com/docs/pricing), [OAuth](https://aistudio.google.com/docs/oauth)
- fal: [terms](https://fal.ai/terms), [retention](https://fal.ai/docs/documentation/model-apis/data-retention)
- OpenAI: [image edit](https://developers.openai.com/api/reference/resources/images/methods/edit), [your data](https://developers.openai.com/api/docs/guides/your-data)
- Black Forest Labs: [API terms](https://bfl.ai/legal/flux-api-service-terms)
- Stability: [release notes](https://docs.stability.ai/release-notes)
- Replicate: [retention](https://replicate.com/docs/topics/predictions/data-retention)
- OpenRouter: [OAuth](https://openrouter.ai/docs/guides/overview/auth/oauth)

## What shapes the design

1. **Sign-in is a pasted key.**
   - Google's OAuth path for the Gemini API is documented "for testing", and the user would still need a Cloud project with billing.
   - It's unclear whether a public app may bill each user's own project; a developer asked on Google's forum in late 2026 and got no answer.
   - So "Sign in with Google" doesn't work yet. A pasted key, with a short guide to getting one, does.
2. **Terms.**
   - **Google:** the Gemini API terms say users must be 18 or older, apps must not be "likely to be accessed by" anyone under 18, and the API is "for professional or business purposes, not for consumer use". An age gate covers the first two points but not the third, so ask Google before shipping.
   - **fal:** its terms say a customer "will not expose any of the Services APIs directly to any End Users", which may or may not cover a user's own key.
   - **Black Forest Labs:** trains on inputs and outputs, so its own API is out. Its models through fal aren't affected.
3. **Results can't be regenerated.**
   - Gemini and OpenAI take no seed.
   - Models retire within one to two years: Imagen in August 2026, Stability's image API in December 2026, `gpt-image-1` in October 2026, Nano Banana 2.5 in March 2027.
   - So the returned patch would be stored with the edit, keeping provider, model and prompt as a record only. That breaks the rule that masks and fills are recipes regenerated on each device, so it needs the maintainer's decision (the open question in `docs/INTEGRATIONS.md`).
4. **Patches come back as 8-bit sRGB.** No service returns 16-bit. We composite them with our own mask, because OpenAI's mask is only guidance, and match tone at the seam.
5. **App Review 5.1.2(i)** (November 2025): the user must agree to personal data going to a third-party AI before it's sent. Show a consent screen per service naming it, what's sent, and a link to its terms.
6. **Content filters.** Gemini filters people and children, with reported false positives on ordinary edits. Travel photos are full of people, so measure how often it refuses.

## To try ourselves before building anything

1. **Nano Banana 3 on our fixtures, at 1K and 2K:**
   - Are unmasked pixels identical after the round trip?
   - Is "remove and fill with the background" clean, compared with LaMa + diffusion on the same spots (`diffusion-inpaint.md`'s crops)?
   - How long does each take?
2. **The same for fal's Bria Eraser and FLUX.1 Fill.** Do fal's seeds give the same output on different days?
3. **Refusals:** how often do Gemini and fal refuse ordinary street and travel photos with people or children in them?
4. **Compositing:** does an 8-bit patch blend into the RGBA16F pipeline without a seam or color shift? Which crop do we send: the neutral render or the graded one?
5. **Storage:** how big can a stored patch be?
   - Photos adjustment data: is there a size limit, and does a 1 to 2 MB edit slow iCloud Photos or reading it back?
   - Sidecars: no limit.
   - Immich metadata: limited by its 10 MB request body.
6. **Terms:** ask Google and fal whether a consumer using their own key in someone else's app is allowed.
7. **App Review:** whether a per-service consent screen meets 5.1.2(i).
