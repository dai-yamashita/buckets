defmodule Buckets.Adapters.AzureBlobTest do
  use ExUnit.Case

  alias Buckets.Adapters.AzureBlob

  import Buckets.Setup
  import Buckets.UploadFixtures

  @skip_unless_configured Application.compile_env(:buckets, TestCloud.AzureBlob) == nil and
                            "requires credentials in secret/azure"
  @azure_opts if(@skip_unless_configured, do: [], else: TestCloud.AzureBlob.config())

  # This is the key of the storage emulator Azurite, which is published by Microsoft.
  @config [
    bucket: "test-container",
    account_name: "devstoreaccount1",
    account_key:
      "Eby8vdM02xNOcqFlqUwJPLlmEtlCDXJ1OUzFT50uSRZ6IFsuFq2UVErCz4I6tq/K1SZFPTOtr/KBHBeksoGMGw==",
    endpoint_url: "http://127.0.0.1:10000/devstoreaccount1"
  ]

  @special_name "日本語 a+b%20?#&.pdf"

  setup :setup_scope

  describe "against a storage account" do
    @describetag :live
    @describetag :live_azure
    @describetag skip: @skip_unless_configured

    test "azure put", context do
      %{data: {:file, path}} = object = pdf_object()
      remote_path = "test/objects/#{context.scope}/simple.pdf"

      assert {:ok, %{}} = AzureBlob.put(object, remote_path, @azure_opts)

      assert {:ok, %{status: 200, body: body} = response} = download(remote_path)
      assert body == File.read!(path)
      assert Req.Response.get_header(response, "content-type") == ["application/pdf"]
    end

    test "azure get", context do
      setup_bucket(context, @azure_opts)

      remote_path = "test/objects/#{context.scope}/simple.pdf"

      assert {:ok, data} = AzureBlob.get(remote_path, @azure_opts)
      assert data == File.read!("priv/simple.pdf")
    end

    test "returns :not_found for a blob that does not exist", context do
      remote_path = "test/objects/#{context.scope}/missing.pdf"

      assert {:error, :not_found} = AzureBlob.get(remote_path, @azure_opts)
      assert {:error, :not_found} = AzureBlob.delete(remote_path, @azure_opts)
    end

    test "delete", context do
      setup_bucket(context, @azure_opts)

      remote_path = "test/objects/#{context.scope}/simple.pdf"

      assert {:ok, %{}} = AzureBlob.delete(remote_path, @azure_opts)
      assert {:error, :not_found} = AzureBlob.get(remote_path, @azure_opts)
    end

    test "copy", context do
      setup_bucket(context, @azure_opts)

      source_path = "test/objects/#{context.scope}/simple.pdf"
      destination_path = "test/objects/#{context.scope}/copy.pdf"

      assert {:ok, %{}} = AzureBlob.copy(source_path, destination_path, @azure_opts)
      assert {:ok, data} = AzureBlob.get(destination_path, @azure_opts)
      assert data == File.read!("priv/simple.pdf")
      assert {:ok, ^data} = AzureBlob.get(source_path, @azure_opts)
    end

    test "copy of a blob that does not exist", context do
      remote_path = "test/objects/#{context.scope}/missing.pdf"

      assert {:error, _reason} = AzureBlob.copy(remote_path, remote_path <> ".copy", @azure_opts)
    end

    test "names with special characters", context do
      object = pdf_object()
      remote_path = "test/objects/#{context.scope}/#{@special_name}"
      copy_path = "test/objects/#{context.scope}/copy of #{@special_name}"

      assert {:ok, %{}} = AzureBlob.put(object, remote_path, @azure_opts)
      assert {:ok, %{}} = AzureBlob.copy(remote_path, copy_path, @azure_opts)

      for path <- [remote_path, copy_path] do
        assert {:ok, data} = AzureBlob.get(path, @azure_opts)
        assert data == File.read!("priv/simple.pdf")
        assert {:ok, %{status: 200, body: ^data}} = download(path)
        assert {:ok, %{}} = AzureBlob.delete(path, @azure_opts)
      end
    end

    test "azure url", context do
      setup_bucket(context, @azure_opts)

      remote_path = "test/objects/#{context.scope}/simple.pdf"

      assert {:ok, %{status: 200, body: body}} = download(remote_path)
      assert body == File.read!("priv/simple.pdf")
    end

    test "rejects an expired signed url", context do
      setup_bucket(context, @azure_opts)

      remote_path = "test/objects/#{context.scope}/simple.pdf"

      assert {:ok, %{status: 403}} = download(remote_path, expires_in: -60)
    end

    test "upload to signed url", context do
      file_content = File.read!("priv/simple.pdf")
      remote_path = "test/objects/#{context.scope}/signed_upload.pdf"

      opts = Keyword.put(@azure_opts, :for_upload, true)
      assert {:ok, %Buckets.SignedURL{url: signed_url}} = AzureBlob.url(remote_path, opts)

      # Azure needs to be told which type of blob to create
      assert {:ok, %{status: 400}} = Req.put(signed_url, body: file_content)

      assert {:ok, %{status: 201}} =
               Req.put(signed_url,
                 body: file_content,
                 headers: [{"x-ms-blob-type", "BlockBlob"}]
               )

      assert {:ok, ^file_content} = AzureBlob.get(remote_path, @azure_opts)
      assert {:ok, %{}} = AzureBlob.delete(remote_path, @azure_opts)
    end

    test "reads and deletes an object uploaded directly" do
      config = Keyword.put(@azure_opts, :uploader, "AzureBlob")

      entry = %Phoenix.LiveView.UploadEntry{
        uuid: Ecto.UUID.generate(),
        client_name: "simple.pdf",
        client_type: "application/pdf",
        client_size: 3028
      }

      TestCloud.AzureBlob.with_config(config, fn ->
        assert {:ok, %{uploader: "AzureBlob", url: signed_url} = meta} =
                 TestCloud.AzureBlob.live_upload(entry)

        # Stand in for the browser
        assert {:ok, %{status: 201}} =
                 Req.put(to_string(signed_url),
                   body: File.read!("priv/simple.pdf"),
                   headers: [{"x-ms-blob-type", "BlockBlob"}]
                 )

        object = Buckets.Object.from_upload({%{entry | done?: true}, meta})

        assert {:ok, data} = TestCloud.AzureBlob.read(object)
        assert data == File.read!("priv/simple.pdf")
        assert {:ok, %{stored?: false}} = TestCloud.AzureBlob.delete(object)
        assert {:error, :not_found} = TestCloud.AzureBlob.read(object)
      end)
    end

    defp download(remote_path, opts \\ []) do
      assert {:ok, %Buckets.SignedURL{url: signed_url}} =
               AzureBlob.url(remote_path, opts ++ @azure_opts)

      Req.get(signed_url, decode_body: false)
    end
  end

  describe "requests" do
    test "put creates a block blob" do
      stub_azure(201)
      object = pdf_object()

      assert {:ok, %{}} = AzureBlob.put(object, "test/objects/simple.pdf", @config)

      assert_received {:request, conn, body}
      assert conn.method == "PUT"
      assert conn.request_path == "/devstoreaccount1/test-container/test/objects/simple.pdf"
      assert conn.query_params["sp"] == "cw"
      assert_in_delta seconds_until(conn.query_params["se"]), 900, 5
      assert Plug.Conn.get_req_header(conn, "x-ms-blob-type") == ["BlockBlob"]
      assert Plug.Conn.get_req_header(conn, "content-type") == ["application/pdf"]
      assert body == File.read!("priv/simple.pdf")
    end

    test "get reads a blob" do
      stub_azure(200, "data")

      assert {:ok, "data"} = AzureBlob.get("test/objects/simple.pdf", @config)

      assert_received {:request, conn, ""}
      assert conn.method == "GET"
      assert conn.request_path == "/devstoreaccount1/test-container/test/objects/simple.pdf"
      assert conn.query_params["sp"] == "r"
    end

    test "get returns JSON as a binary" do
      stub_azure(200, ~s({"a": 1}), "application/json")

      assert AzureBlob.get("test/objects/data.json", @config) == {:ok, ~s({"a": 1})}
    end

    test "delete deletes a blob" do
      stub_azure(202)

      assert {:ok, %{}} = AzureBlob.delete("test/objects/simple.pdf", @config)

      assert_received {:request, conn, ""}
      assert conn.method == "DELETE"
      assert conn.request_path == "/devstoreaccount1/test-container/test/objects/simple.pdf"
      assert conn.query_params["sp"] == "d"
    end

    test "copy puts the blob from a URL that can read the source" do
      stub_azure(201)

      assert {:ok, %{}} = AzureBlob.copy("test/objects/a b.pdf", "test/objects/copy.pdf", @config)

      assert_received {:request, conn, ""}
      assert conn.method == "PUT"
      assert conn.request_path == "/devstoreaccount1/test-container/test/objects/copy.pdf"
      assert conn.query_params["sp"] == "cw"
      assert Plug.Conn.get_req_header(conn, "x-ms-blob-type") == ["BlockBlob"]

      assert [source_url] = Plug.Conn.get_req_header(conn, "x-ms-copy-source")
      source_url = URI.parse(source_url)
      assert source_url.path == "/devstoreaccount1/test-container/test/objects/a%20b.pdf"
      assert URI.decode_query(source_url.query)["sp"] == "r"
    end

    # The stub receives the request before the client adds headers, so listen on a socket
    test "copy sends a Content-Length of 0, which Azure requires" do
      {:ok, socket} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
      {:ok, port} = :inet.port(socket)

      server =
        Task.async(fn ->
          {:ok, connection} = :gen_tcp.accept(socket, 5000)
          {:ok, request} = :gen_tcp.recv(connection, 0, 5000)
          :ok = :gen_tcp.send(connection, "HTTP/1.1 201 Created\r\ncontent-length: 0\r\n\r\n")
          request
        end)

      config = Keyword.put(@config, :endpoint_url, "http://127.0.0.1:#{port}")

      assert {:ok, %{}} = AzureBlob.copy("a.pdf", "b.pdf", config)
      assert server |> Task.await() |> String.downcase() =~ "content-length: 0\r\n"
    end

    test "returns :not_found for a 404" do
      stub_azure(404, "<Error/>")

      assert {:error, :not_found} = AzureBlob.put(pdf_object(), "a.pdf", @config)
      assert {:error, :not_found} = AzureBlob.get("a.pdf", @config)
      assert {:error, :not_found} = AzureBlob.delete("a.pdf", @config)
      assert {:error, :not_found} = AzureBlob.copy("a.pdf", "b.pdf", @config)
    end

    test "returns the status and body of other errors" do
      stub_azure(403, "<Error>AuthenticationFailed</Error>")

      assert {:error, {:http_error, 403, "<Error>AuthenticationFailed</Error>"}} =
               AzureBlob.get("a.pdf", @config)
    end

    test "returns the reason when the request fails" do
      Buckets.HTTPStub.stub(&Req.Test.transport_error(&1, :econnrefused))

      assert {:error, {:request_failed, %Req.TransportError{reason: :econnrefused}}} =
               AzureBlob.put(pdf_object(), "a.pdf", @config)
    end

    # Answers every request with the status and body, and sends it to the test
    defp stub_azure(status, body \\ "", content_type \\ "application/xml") do
      test_pid = self()

      Buckets.HTTPStub.stub(fn conn ->
        {:ok, request_body, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:request, Plug.Conn.fetch_query_params(conn), request_body})

        conn
        |> Plug.Conn.put_resp_content_type(content_type)
        |> Plug.Conn.send_resp(status, body)
      end)
    end
  end

  describe "url/2" do
    test "signs a read that is valid for 1 hour" do
      assert {:ok, signed_url} = AzureBlob.url("test/objects/simple.pdf", @config)

      assert query(signed_url)["sp"] == "r"
      assert_in_delta expires_in(signed_url), 3600, 5

      assert to_string(signed_url) =~
               "http://127.0.0.1:10000/devstoreaccount1/test-container/test/objects/simple.pdf?"
    end

    test "signs an upload that is valid for 15 minutes" do
      assert {:ok, signed_url} = AzureBlob.url("simple.pdf", [for_upload: true] ++ @config)

      assert query(signed_url)["sp"] == "cw"
      assert_in_delta expires_in(signed_url), 900, 5
    end

    test "honours :expires_in" do
      assert {:ok, signed_url} = AzureBlob.url("simple.pdf", [expires_in: 300] ++ @config)
      assert_in_delta expires_in(signed_url), 300, 5

      opts = [expires_in: 300, for_upload: true] ++ @config
      assert {:ok, signed_url} = AzureBlob.url("simple.pdf", opts)
      assert_in_delta expires_in(signed_url), 300, 5
    end

    test "returns the location of the blob" do
      assert {:ok, signed_url} = AzureBlob.url("simple.pdf", @config)
      assert signed_url.location == %Buckets.Location{path: "simple.pdf", config: @config}
    end

    defp query(signed_url) do
      signed_url |> to_string() |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    end

    defp expires_in(signed_url), do: signed_url |> query() |> Map.fetch!("se") |> seconds_until()
  end

  defp seconds_until(expiry) do
    {:ok, expires_at, 0} = DateTime.from_iso8601(expiry)
    DateTime.diff(expires_at, DateTime.utc_now())
  end

  describe "validate_config/1" do
    test "accepts valid config" do
      config = [adapter: AzureBlob] ++ @config

      assert {:ok, ^config} = AzureBlob.validate_config(config)
    end

    test "accepts valid config with optional fields" do
      config = [adapter: AzureBlob, path: "/custom/path", uploader: "AzureBlob"] ++ @config

      assert {:ok, ^config} = AzureBlob.validate_config(config)
    end

    test "accepts valid config without an endpoint" do
      config = [adapter: AzureBlob] ++ Keyword.delete(@config, :endpoint_url)

      assert {:ok, ^config} = AzureBlob.validate_config(config)
    end

    test "rejects config missing required fields" do
      config = [adapter: AzureBlob, bucket: "test-container"]

      assert {:error, [:account_name, :account_key]} = AzureBlob.validate_config(config)
    end

    test "rejects config with unknown fields" do
      config = [adapter: AzureBlob, unknown_field: "value"] ++ @config

      assert {:error, [:unknown_field]} = AzureBlob.validate_config(config)
    end
  end
end
