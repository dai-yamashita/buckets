# Direct Uploads with LiveView

This guide shows how to implement direct-to-cloud uploads using Phoenix LiveView, allowing users to upload files directly to your storage provider without going through your server.

## Overview

Direct uploads improve performance and reduce server load by:
- Uploading files directly from the browser to cloud storage
- Reducing bandwidth usage on your servers
- Enabling progress tracking and cancellation
- Supporting large file uploads

## Basic Setup

### 1. Configure Your Cloud Module

Enable direct uploads by setting the `uploader` option:

```elixir
config :my_app, MyApp.Cloud,
  adapter: Buckets.Adapters.S3,
  bucket: "my-uploads",
  uploader: "S3",  # or "GCS" for Google Cloud Storage, "AzureBlob" for Azure Blob Storage
  # ... other config
```

### 2. Basic LiveView Upload

```elixir
defmodule MyAppWeb.UploadLive do
  use MyAppWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:uploaded_files, [])
     |> allow_upload(:avatar,
       accept: ~w(.jpg .jpeg .png),
       max_entries: 1,
       max_file_size: 5_000_000,
       external: &presign_upload/2
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <form id="upload-form" phx-submit="save" phx-change="validate">
      <.live_file_input upload={@uploads.avatar} />
      <button type="submit">Upload</button>
    </form>

    <div :for={file <- @uploaded_files}>
      Uploaded: <%= file.filename %>
    </div>
    """
  end

  defp presign_upload(entry, socket) do
    {:ok, config} = MyApp.Cloud.live_upload(entry)
    {:ok, config, socket}
  end

  @impl true
  def handle_event("validate", _params, socket) do
    {:noreply, socket}
  end

  @impl true
  def handle_event("save", _params, socket) do
    uploaded_files =
      consume_uploaded_entries(socket, :avatar, fn meta, entry ->
        object = Buckets.Object.from_upload({entry, meta})
        {:ok, object}
      end)

    {:noreply, update(socket, :uploaded_files, &(&1 ++ uploaded_files))}
  end
end
```

### 3. JavaScript Uploader

The map that `live_upload/2` returns, `%{uploader: ..., url: ...}`, reaches the browser as `entry.meta`. The browser looks up the uploader named by `entry.meta.uploader` in the `uploaders` option of `LiveSocket`. Buckets doesn't ship one, so you add it to your app.

The one difference from an uploader for an S3 or GCS signed URL is the `x-ms-blob-type: BlockBlob` header. Azure Blob requires it on every upload and rejects the request without it. See [Put Blob](https://learn.microsoft.com/en-us/rest/api/storageservices/put-blob).

For `uploader: "AzureBlob"`, create `assets/js/uploaders.js`. It sends the file to `entry.meta.url` with a `PUT`:

```javascript
let Uploaders = {}

Uploaders.AzureBlob = function(entries, onViewError){
  entries.forEach(entry => {
    let xhr = new XMLHttpRequest()
    onViewError(() => xhr.abort())
    // Azure Blob answers 201 Created when the blob has been written
    xhr.onload = () => xhr.status === 201 ? entry.progress(100) : entry.error()
    xhr.onerror = () => entry.error()
    xhr.upload.addEventListener("progress", (event) => {
      if(event.lengthComputable){
        let percent = Math.round((event.loaded / event.total) * 100)
        if(percent < 100){ entry.progress(percent) }
      }
    })

    xhr.open("PUT", entry.meta.url, true)
    xhr.setRequestHeader("x-ms-blob-type", "BlockBlob")
    xhr.send(entry.file)
  })
}

export default Uploaders
```

`entry.progress/1` reports progress to the LiveView, and `entry.error/0` fails the entry with `:external_client_failure` (see [Error Handling](#error-handling)). From LiveView 1.2.10 on, you can also call `entry.onCancel(() => xhr.abort())` to stop the request when the user cancels the entry.

Then pass the uploaders to `LiveSocket` in `assets/js/app.js`:

```javascript
import Uploaders from "./uploaders"

let liveSocket = new LiveSocket("/live", Socket, {
  params: {_csrf_token: csrfToken},
  uploaders: Uploaders
})
```

For S3, use the uploader under "Direct to S3-Compatible" in the Phoenix guide on [External uploads](https://hexdocs.pm/phoenix_live_view/external-uploads.html). The one under "Direct to S3" posts a form, which does not work with the signed URLs of Buckets.

Set up the CORS rules in [CORS Configuration](#cors-configuration) before you try an upload. Without them the browser blocks the request, and the error shows only in the browser console.

## Multiple File Uploads

```elixir
def mount(_params, _session, socket) do
  {:ok,
   socket
   |> assign(:uploaded_files, [])
   |> allow_upload(:documents,
     accept: ~w(.pdf .doc .docx),
     max_entries: 10,
     max_file_size: 10_000_000,
     external: &presign_upload/2,
     auto_upload: true
   )}
end
```

## Error Handling

```elixir
def render(assigns) do
  ~H"""
  <div :for={err <- upload_errors(@uploads.avatar)} class="error">
    <%= error_to_string(err) %>
  </div>

  <div :for={entry <- @uploads.avatar.entries}>
    <div :for={err <- upload_errors(@uploads.avatar, entry)} class="error">
      <%= error_to_string(err) %>
    </div>
  </div>
  """
end

defp error_to_string(:too_large), do: "File is too large"
defp error_to_string(:not_accepted), do: "File type not accepted"
defp error_to_string(:too_many_files), do: "Too many files"
defp error_to_string(:external_client_failure), do: "Upload failed"
defp error_to_string(%{reason: reason}), do: reason

defp presign_upload(entry, socket) do
  case MyApp.Cloud.live_upload(entry) do
    {:ok, config} ->
      {:ok, config, socket}

    {:error, _reason} ->
      {:error, %{reason: "Failed to generate upload URL"}, socket}
  end
end
```

## CORS Configuration

For direct uploads to work, configure CORS on your bucket:

### S3 CORS

```xml
<?xml version="1.0" encoding="UTF-8"?>
<CORSConfiguration>
  <CORSRule>
    <AllowedOrigin>https://myapp.com</AllowedOrigin>
    <AllowedMethod>PUT</AllowedMethod>
    <AllowedMethod>POST</AllowedMethod>
    <AllowedHeader>*</AllowedHeader>
    <ExposeHeader>ETag</ExposeHeader>
    <MaxAgeSeconds>3000</MaxAgeSeconds>
  </CORSRule>
</CORSConfiguration>
```

### GCS CORS

```json
[
  {
    "origin": ["https://myapp.com"],
    "method": ["PUT", "POST"],
    "responseHeader": ["*"],
    "maxAgeSeconds": 3600
  }
]
```

### Azure Blob CORS

CORS rules belong to the Blob service of the storage account, not to a container. The uploader above sends the `x-ms-blob-type` header, and the browser adds a `content-type` header from the file's type, so both must be allowed:

```sh
az storage cors add --services b --methods PUT \
  --origins https://myapp.com \
  --allowed-headers x-ms-blob-type content-type \
  --max-age 3600 \
  --account-name mystorageaccount
```

`--origins` takes the origin of your own page, such as `https://myapp.com`, or `http://localhost:4000` during development.

Without `--account-key`, the Azure CLI looks up an account key with your `az login` session. To set the rule on Azurite, use `--account-name devstoreaccount1` and also pass `--account-key` and `--service-endpoint http://127.0.0.1:10000/devstoreaccount1`.
