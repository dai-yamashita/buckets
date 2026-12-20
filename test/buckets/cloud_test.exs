defmodule Buckets.CloudTest do
  use ExUnit.Case

  @skip_unless_gcs Application.compile_env(:buckets, TestCloud.GCS) == nil and
                     "requires credentials in secret/gcs"
  @skip_unless_s3 Application.compile_env(:buckets, TestCloud.S3) == nil and
                    "requires credentials in secret/s3"
  @skip_unless_azure Application.compile_env(:buckets, TestCloud.AzureBlob) == nil and
                       "requires credentials in secret/azure"

  describe "expires_in" do
    setup do
      TestCloud.put_dynamic_config(
        adapter: Buckets.Adapters.S3,
        bucket: "test-bucket",
        region: "us-east-1",
        access_key_id: "test-key",
        secret_access_key: "test-secret",
        path: "test/objects",
        uploader: "S3"
      )

      object = Buckets.Object.from_file("priv/simple.pdf")
      location = Buckets.Location.new("test/objects/simple.pdf", TestCloud.config())

      entry = %Phoenix.LiveView.UploadEntry{
        uuid: Ecto.UUID.generate(),
        client_name: "simple.pdf",
        client_type: "application/pdf",
        client_size: 3028
      }

      %{object: %{object | location: location}, entry: entry}
    end

    test "is passed through url/2", %{object: object} do
      assert expires(TestCloud.url(object)) == "60"
      assert expires(TestCloud.url(object, expires_in: 300)) == "300"
      assert expires(TestCloud.url(object, expires_in: 300, for_upload: true)) == "300"
    end

    test "is passed through live_upload/2", %{entry: entry} do
      assert {:ok, %{url: url}} = TestCloud.live_upload(entry)
      assert expires({:ok, url}) == "900"

      assert {:ok, %{url: url}} = TestCloud.live_upload(entry, expires_in: 300)
      assert expires({:ok, url}) == "300"
    end

    defp expires({:ok, signed_url}) do
      %{query: query} = URI.parse(to_string(signed_url))
      URI.decode_query(query)["X-Amz-Expires"]
    end
  end

  describe "insert/2" do
    @tag :live
    @tag :live_gcs
    @tag skip: @skip_unless_gcs

    test "inserts path to google" do
      assert {:ok, %{stored?: true} = object} =
               TestCloud.GCS.insert("priv/simple.pdf")

      assert object.uuid != nil
      assert object.filename == "simple.pdf"
      assert object.data == {:file, "priv/simple.pdf"}
      assert object.metadata == %{content_type: "application/pdf", content_size: 3028}
      assert object.location.path =~ "test/objects/"

      object = %{object | data: nil}

      assert {:ok, object} = TestCloud.GCS.load(object, to: {:tmp, "_scope"})
      assert {:file, _path} = object.data

      assert {:ok, object} = TestCloud.GCS.load(object, force: true)
      assert {:data, _data} = object.data
    end

    @tag :live
    @tag :live_s3
    @tag skip: @skip_unless_s3

    test "inserts path to amazon" do
      assert {:ok, %{stored?: true} = object} =
               TestCloud.S3.insert("priv/simple.pdf")

      assert object.uuid != nil
      assert object.filename == "simple.pdf"
      assert object.data == {:file, "priv/simple.pdf"}
      assert object.metadata == %{content_type: "application/pdf", content_size: 3028}
      assert object.location.path =~ "test/objects/"

      object = %{object | data: nil}

      assert {:ok, object} = TestCloud.S3.load(object, to: {:tmp, "_scope"})
      assert {:file, _path} = object.data

      assert {:ok, object} = TestCloud.S3.load(object, force: true)
      assert {:data, _data} = object.data
    end

    @tag :live
    @tag :live_azure
    @tag skip: @skip_unless_azure

    test "inserts, copies and deletes path in azure" do
      assert {:ok, %{stored?: true} = object} =
               TestCloud.AzureBlob.insert("priv/simple.pdf")

      assert object.location.path =~ "test/objects/"

      object = %{object | data: nil}

      assert {:ok, object} = TestCloud.AzureBlob.load(object, to: {:tmp, "_scope"})
      assert {:file, _path} = object.data

      assert {:ok, object} = TestCloud.AzureBlob.load(object, force: true)
      assert {:data, data} = object.data

      assert {:ok, copied} =
               TestCloud.AzureBlob.copy(object, "test/objects/copied/#{object.uuid}.pdf")

      assert {:ok, ^data} = TestCloud.AzureBlob.read(copied)

      for object <- [%{object | data: nil}, copied] do
        assert {:ok, %{stored?: false}} = TestCloud.AzureBlob.delete(object)
        assert {:error, :not_found} = TestCloud.AzureBlob.read(object)
      end
    end

    test "inserts path" do
      assert {:ok, %{stored?: true} = object} = TestCloud.insert("priv/simple.pdf")

      assert object.uuid != nil
      assert object.filename == "simple.pdf"
      assert object.data == {:file, "priv/simple.pdf"}
      assert object.metadata == %{content_type: "application/pdf", content_size: 3028}
      assert object.location.path =~ "test/objects/"
    end

    test "inserts path with custom config" do
      custom_config = [
        adapter: Buckets.Adapters.Volume,
        bucket: System.tmp_dir!(),
        path: "test_other/objects"
      ]

      assert {:ok, %{stored?: true} = object} =
               TestCloud.with_config(custom_config, fn ->
                 TestCloud.insert("priv/simple.pdf")
               end)

      assert object.uuid != nil
      assert object.filename == "simple.pdf"
      assert object.data == {:file, "priv/simple.pdf"}
      assert object.metadata == %{content_type: "application/pdf", content_size: 3028}
      assert object.location.path =~ "test_other/objects/"
    end

    test "inserts and copies object" do
      assert {:ok, %{stored?: true} = object} = TestCloud.insert("priv/simple.pdf")

      dest_path = "test/objects/copied/simple_copy.pdf"
      assert {:ok, %{stored?: true} = copied} = TestCloud.copy(object, dest_path)

      assert copied.uuid != object.uuid
      assert copied.filename == "simple_copy.pdf"
      assert copied.data == nil
      assert copied.location.path == dest_path

      # Both objects should be readable
      assert {:ok, original_data} = TestCloud.read(object)
      assert {:ok, copied_data} = TestCloud.read(copied)
      assert original_data == copied_data
    end

    test "inserts object" do
      object = Buckets.Object.from_file("priv/simple.pdf")

      assert {:ok, %{stored?: true} = object} = TestCloud.insert(object)

      assert object.uuid != nil
      assert object.filename == "simple.pdf"
      assert object.data == {:file, "priv/simple.pdf"}
      assert object.metadata == %{content_type: "application/pdf", content_size: 3028}
      assert object.location.path =~ "test/objects/"
    end
  end

  describe "live_upload/2" do
    setup do
      TestCloud.put_dynamic_config(
        adapter: Buckets.Adapters.Volume,
        bucket: System.tmp_dir!(),
        base_url: "http://localhost:4000",
        path: "test/objects",
        uploader: "S3"
      )

      entry = %Phoenix.LiveView.UploadEntry{
        uuid: Ecto.UUID.generate(),
        client_name: "simple.pdf",
        client_type: "application/pdf",
        client_size: 3028
      }

      {:ok, meta} = TestCloud.live_upload(entry)

      # Stand in for the browser, which uploads straight to the signed URL.
      path = Path.join(System.tmp_dir!(), meta.url.location.path)
      File.mkdir_p!(Path.dirname(path))
      File.cp!("priv/simple.pdf", path)

      %{meta: meta, object: Buckets.Object.from_upload({%{entry | done?: true}, meta})}
    end

    test "returns a signed upload url and the uploader", %{meta: meta} do
      assert meta.uploader == "S3"
      assert to_string(meta.url) =~ "verb=PUT"
    end

    test "stores the resolved cloud config in the location", %{object: object} do
      assert object.stored?
      assert object.location.config == TestCloud.config()
    end

    test "returns an object that can be read, signed and deleted", %{object: object} do
      assert {:ok, data} = TestCloud.read(object)
      assert data == File.read!("priv/simple.pdf")

      # A download url, even though the object came from an upload url
      assert {:ok, signed_url} = TestCloud.url(object)
      refute to_string(signed_url) =~ "verb=PUT"

      assert {:ok, %{stored?: false}} = TestCloud.delete(object)
      assert {:error, _reason} = TestCloud.read(object)
    end
  end

  describe "url/2" do
    test "returns the location of the object" do
      {:ok, object} = TestCloud.insert("priv/simple.pdf")

      assert {:ok, signed_url} = TestCloud.url(object, for_upload: true)
      assert signed_url.location == object.location
    end
  end

  describe "copy/2 with S3 objects" do
    @source_path "test/objects/source.pdf"
    @destination_path "test/objects/destination.pdf"

    setup do
      test_pid = self()

      Buckets.HTTPStub.stub(fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        [authorization] = Plug.Conn.get_req_header(conn, "authorization")
        [_match, access_key_id] = Regex.run(~r{Credential=([^/]+)/}, authorization)

        send(
          test_pid,
          {:request,
           %{
             method: conn.method,
             host: conn.host,
             path: conn.request_path,
             access_key_id: access_key_id,
             copy_source: Plug.Conn.get_req_header(conn, "x-amz-copy-source"),
             body: body
           }}
        )

        case conn.method do
          "GET" -> Plug.Conn.send_resp(conn, 200, "source data")
          "PUT" -> Plug.Conn.send_resp(conn, 200, "")
        end
      end)
    end

    test "copies on the server when the config differs in key order, :path and :uploader" do
      source_config = s3_config()
      dest_config = s3_config(path: "other/path", uploader: "S3")

      assert {:ok, copied} = copy(Enum.reverse(source_config), dest_config)

      assert copied.location.path == @destination_path

      assert requests() == [
               %{
                 method: "PUT",
                 host: "a.example.test",
                 path: "/shared-bucket/#{@destination_path}",
                 access_key_id: "test-key",
                 copy_source: ["/shared-bucket/#{@source_path}"],
                 body: ""
               }
             ]
    end

    for {key, value} <- [
          endpoint_url: "https://b.example.test",
          bucket: "other-bucket",
          region: "eu-west-1",
          access_key_id: "other-key"
        ] do
      test "downloads and uploads when only #{inspect(key)} differs" do
        source_config = s3_config()
        dest_config = s3_config([{unquote(key), unquote(value)}])

        assert {:ok, copied} = copy(source_config, dest_config)

        assert copied.location.config == dest_config

        assert requests() == [
                 %{
                   method: "GET",
                   host: "a.example.test",
                   path: "/shared-bucket/#{@source_path}",
                   access_key_id: "test-key",
                   copy_source: [],
                   body: ""
                 },
                 %{
                   method: "PUT",
                   host: URI.parse(dest_config[:endpoint_url]).host,
                   path: "/#{dest_config[:bucket]}/#{@destination_path}",
                   access_key_id: dest_config[:access_key_id],
                   copy_source: [],
                   body: "source data"
                 }
               ]
      end
    end

    defp s3_config(opts \\ []) do
      config =
        [
          adapter: Buckets.Adapters.S3,
          bucket: "shared-bucket",
          region: "us-east-1",
          endpoint_url: "https://a.example.test",
          access_key_id: "test-key",
          secret_access_key: "test-secret",
          path: "test/objects"
        ]
        |> Keyword.merge(opts)

      TestCloud.with_config(config, &TestCloud.config/0)
    end

    # The object is stored with the source config, and copied with the config of TestCloud
    defp copy(source_config, dest_config) do
      object = Buckets.Object.new("uuid", "source.pdf", location: {@source_path, source_config})

      TestCloud.with_config(dest_config, fn ->
        TestCloud.copy(object, @destination_path)
      end)
    end

    defp requests() do
      receive do
        {:request, request} -> [request | requests()]
      after
        0 -> []
      end
    end
  end
end
